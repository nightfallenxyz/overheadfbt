import CryptoKit
import Foundation
import Network
import Security

/// Phone-to-phone camera streaming on the local network.
///
/// The camera phone advertises itself with Bonjour and sends JPEG frames over TLS with a
/// pre-shared key made from the pairing code, so only a phone given the code can watch.
/// Each frame is: 4 bytes JPEG length, 4 bytes field of view (Float), 4 bytes detection length,
/// then the detection (JSON, if the camera phone runs detection) and the JPEG (may be empty).
/// The viewer sends back 2 bytes of detection settings.
public enum CameraStream {
    public static let service = "_ofbtcam._tcp"
    static let maximumFrame = 4_000_000

    public static func makeCode() -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        return String((0..<10).map { _ in alphabet.randomElement()! })
    }

    static func normalize(_ code: String) -> String {
        code.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    static func parameters(code: String) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let identity = Data("OverheadFBT".utf8)
        let key = HMAC<SHA256>.authenticationCode(for: identity, using: SymmetricKey(data: Data(normalize(code).utf8)))
        let keyData = key.withUnsafeBytes { DispatchData(bytes: $0) }
        let identityData = identity.withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions,
                                                keyData as __DispatchData, identityData as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(tls.securityProtocolOptions,
                                                    tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        return NWParameters(tls: tls, tcp: tcp)
    }
}

/// What the processing phone asks of a camera phone that runs detection.
public struct DetectionSettings: Equatable, Sendable {
    public var lowerBody: Bool
    /// CGImagePropertyOrientation raw value from the calibration.
    public var orientation: UInt8
    public init(lowerBody: Bool = false, orientation: UInt8 = 1) { self.lowerBody = lowerBody; self.orientation = orientation }
}

/// Runs on the camera phone. One viewer at a time.
public final class CameraStreamServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "camera.stream.server")
    private var listener: NWListener?
    private var viewer: NWConnection?
    private var pending: [NWConnection] = []
    private var busy = false
    public var onStatus: (@Sendable (String) -> Void)?
    public var onReady: (@Sendable (UInt16) -> Void)?
    public var onSettings: (@Sendable (DetectionSettings) -> Void)?

    public init() {}

    public func start(code: String, name: String? = nil) throws {
        let listener = try NWListener(using: CameraStream.parameters(code: code))
        listener.service = NWListener.Service(name: name, type: CameraStream.service)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            switch state {
            case .ready:
                self?.onStatus?("Waiting for the other phone")
                if let port = listener?.port { self?.onReady?(port.rawValue) }
            case .failed(let error): self?.onStatus?("Failed: \(error.localizedDescription)")
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
        queue.sync { self.listener = listener }
        listener.start(queue: queue)
    }

    private func accept(_ c: NWConnection) {
        pending.append(c)
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c else { return }
            switch state {
            case .ready:
                // Only a connection that passed the TLS handshake may replace the viewer.
                self.viewer?.cancel()
                self.viewer = c
                self.busy = false
                self.pending.removeAll { $0 === c }
                self.onStatus?("Streaming")
                self.readSettings(c)
            case .failed, .waiting:
                c.cancel()
            case .cancelled:
                self.pending.removeAll { $0 === c }
                if self.viewer === c {
                    self.viewer = nil
                    self.onStatus?("Waiting for the other phone")
                }
            default: break
            }
        }
        c.start(queue: queue)
    }

    private func readSettings(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 2, maximumLength: 2) { [weak self, weak c] data, _, _, _ in
            guard let self, let c, self.viewer === c else { return }
            guard let data, data.count == 2 else { c.cancel(); return }
            let bytes = [UInt8](data)
            self.onSettings?(DetectionSettings(lowerBody: bytes[0] == 1, orientation: bytes[1]))
            self.readSettings(c)
        }
    }

    /// False while the previous frame is still being sent, so frames are dropped, not queued.
    public var canSend: Bool { queue.sync { viewer != nil && !busy } }

    public func send(_ jpeg: Data, fieldOfView: Float, detection: PoseFrame? = nil) {
        queue.async { [self] in
            let detected = detection.flatMap { try? JSONEncoder().encode($0) } ?? Data()
            guard let viewer, !busy, jpeg.count + detected.count <= CameraStream.maximumFrame else { return }
            busy = true
            var packet = Data()
            for value in [UInt32(jpeg.count), fieldOfView.bitPattern, UInt32(detected.count)] {
                withUnsafeBytes(of: value.bigEndian) { packet.append(contentsOf: $0) }
            }
            packet.append(detected)
            packet.append(jpeg)
            viewer.send(content: packet, completion: .contentProcessed { [weak self, weak viewer] error in
                guard let self, self.viewer === viewer else { return }
                self.busy = false
                if error != nil { viewer?.cancel() }
            })
        }
    }

    public func stop() {
        queue.sync {
            listener?.cancel(); listener = nil
            viewer?.cancel(); viewer = nil
            pending.forEach { $0.cancel() }
            pending = []
        }
    }
}

/// Runs on the processing phone. Finds the camera phone and reconnects after dropouts.
public final class CameraStreamClient: @unchecked Sendable {
    private let queue = DispatchQueue(label: "camera.stream.client")
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var found: [NWEndpoint] = []
    private var fixed: NWEndpoint?
    private var attempt = 0
    private var code = ""
    private var running = false
    public var onFrame: (@Sendable (Data, Float, PoseFrame?) -> Void)?
    private var settings = DetectionSettings()
    private var ready = false
    public var onStatus: (@Sendable (String) -> Void)?

    public init() {}

    /// - Parameter endpoint: connect here instead of searching with Bonjour.
    public func start(code: String, endpoint: NWEndpoint? = nil) {
        queue.async { [self] in
            self.code = code
            fixed = endpoint
            running = true
            onStatus?("Looking for the camera phone")
            if endpoint == nil {
                let browser = NWBrowser(for: .bonjour(type: CameraStream.service, domain: nil), using: .tcp)
                browser.browseResultsChangedHandler = { [weak self] results, _ in
                    guard let self else { return }
                    self.found = results.map(\.endpoint)
                    self.connect()
                }
                self.browser = browser
                browser.start(queue: queue)
            }
            connect()
        }
    }

    private func connect() {
        guard running, connection == nil else { return }
        let targets = fixed.map { [$0] } ?? found
        guard !targets.isEmpty else { return }
        let c = NWConnection(to: targets[attempt % targets.count], using: CameraStream.parameters(code: code))
        connection = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, self.connection === c else { return }
            switch state {
            case .ready:
                self.ready = true
                self.sendSettings()
                self.onStatus?("Connected")
                self.readHeader(c)
            case .failed, .waiting:
                self.retry(c)
            default: break
            }
        }
        c.start(queue: queue)
    }

    private func retry(_ c: NWConnection) {
        guard connection === c else { return }
        c.cancel()
        connection = nil
        ready = false
        attempt += 1
        onStatus?("Not connected. Check the code and Wi-Fi; retrying")
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.connect() }
    }

    public func update(_ new: DetectionSettings) {
        queue.async { [self] in
            guard new != settings else { return }
            settings = new
            sendSettings()
        }
    }

    private func sendSettings() {
        guard ready else { return }
        connection?.send(content: Data([settings.lowerBody ? 1 : 0, settings.orientation]), completion: .idempotent)
    }

    private func readHeader(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 12, maximumLength: 12) { [weak self] data, _, _, _ in
            guard let self, self.connection === c else { return }
            guard let data, data.count == 12 else { return self.retry(c) }
            let bytes = [UInt8](data)
            func word(_ i: Int) -> UInt32 { bytes[i..<i + 4].reduce(0) { $0 << 8 | UInt32($1) } }
            let jpeg = Int(word(0)), detected = Int(word(8))
            guard jpeg + detected > 0, jpeg + detected <= CameraStream.maximumFrame else { return self.retry(c) }
            self.readBody(c, jpeg: jpeg, detected: detected, fieldOfView: Float(bitPattern: word(4)))
        }
    }

    private func readBody(_ c: NWConnection, jpeg: Int, detected: Int, fieldOfView: Float) {
        let length = jpeg + detected
        c.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, _ in
            guard let self, self.connection === c else { return }
            guard let data, data.count == length else { return self.retry(c) }
            let pose = detected > 0 ? try? JSONDecoder().decode(PoseFrame.self, from: data.prefix(detected)) : nil
            self.onFrame?(Data(data.suffix(jpeg)), fieldOfView, pose)
            self.readHeader(c)
        }
    }

    public func stop() {
        queue.sync {
            running = false
            ready = false
            browser?.cancel(); browser = nil
            connection?.cancel(); connection = nil
            found = []
        }
    }
}
