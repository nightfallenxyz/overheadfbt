import Foundation
import simd

public struct SlimeVRSettings: Codable, Equatable, Sendable {
    public var host = ""
    public var vmcPort: UInt16 = 39540
    public var apiPort: UInt16 = 21110
    public var rate: Double = 30
    public var enabled: Set<TrackerPoint> = [.head, .chest, .waist, .leftKnee, .rightKnee, .leftFoot, .rightFoot]
    public var assignment: [TrackerPoint: SlimeBodyPart] = [:]
    public var autoAssign = true
    public init() {}
    public func part(_ p: TrackerPoint) -> SlimeBodyPart { assignment[p] ?? SlimeBodyPart.defaultFor(p) }
}

public enum SlimeVRState: String, Sendable {
    case stopped = "Off"
    case connecting = "Connecting…"
    case serverReachable = "Server found, no trackers registered"
    case connected = "Connected"
    case lost = "Connection lost, retrying…"
}

public struct SlimeVRStatus: Sendable {
    public var state: SlimeVRState = .stopped
    public var trackers: [TrackerPoint: ServerTracker] = [:]
    public var lastResponse: Date?
    public var packetsSent = 0
    public var packetRate: Double = 0
    public var error: String?
    public var receivingCount: Int { trackers.values.filter(\.isOK).count }
    public init() {}
}

/// Streams trackers to the server's VMC input and confirms through the server's SolarXR
/// WebSocket API that they were actually registered and updated.
public actor SlimeVRConnection {
    private var settings = SlimeVRSettings()
    private var udp: UDPSender?
    private var socket: URLSessionWebSocketTask?
    private var session: URLSession?
    private var loop: Task<Void, Never>?
    private var receiver: Task<Void, Never>?
    private var status = SlimeVRStatus()
    private var skeleton = Skeleton()
    private var skeletonReceived = Date.distantPast
    private var sentHistory: [TrackerPoint: [(Date, SIMD3<Float>)]] = [:]
    private var lastAssignRequest: [TrackerPoint: Date] = [:]
    private var socketOpened = Date.distantPast
    private var rateSample = (date: Date(), count: 0)

    public init() {}

    public func start(_ settings: SlimeVRSettings) {
        stop()
        self.settings = settings
        status = SlimeVRStatus()
        status.state = .connecting
        udp = UDPSender(host: settings.host, port: settings.vmcPort)
        openSocket()
        loop = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                guard let self else { return }
                let rate = await self.step(tick: tick)
                tick += 1
                try? await Task.sleep(nanoseconds: UInt64(1_000_000_000 / rate))
            }
        }
    }

    public func stop() {
        loop?.cancel(); loop = nil
        closeSocket()
        udp?.close(); udp = nil
        status = SlimeVRStatus()
        sentHistory = [:]
    }

    public func reconnect() { if loop != nil { start(settings) } }

    public func update(_ skeleton: Skeleton) { self.skeleton = skeleton; skeletonReceived = Date() }

    public func snapshot() -> SlimeVRStatus { status }

    private func openSocket() {
        closeSocket()
        var components = URLComponents()
        components.scheme = "ws"
        components.host = settings.host
        components.port = Int(settings.apiPort)
        guard !settings.host.isEmpty, let url = components.url else { status.error = "Enter the server IP address"; return }
        let session = URLSession(configuration: .ephemeral)
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = 16 * 1024 * 1024
        self.session = session
        socket = task
        socketOpened = Date()
        task.resume()
        receiver = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    // The server also sends legacy JSON text messages; only binary is SolarXR.
                    if case .data(let data) = try await task.receive() { await self?.handle(data) }
                } catch {
                    await self?.socketFailed(task, error.localizedDescription)
                    return
                }
            }
        }
    }

    private func closeSocket() {
        receiver?.cancel(); receiver = nil
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        session?.invalidateAndCancel(); session = nil
    }

    private func socketFailed(_ task: URLSessionWebSocketTask, _ message: String) {
        guard task === socket else { return }
        status.error = message
        closeSocket()
        socketOpened = Date()
    }

    private func step(tick: Int) -> Double {
        let now = Date()
        let rate = max(1, min(60, settings.rate))
        // Trackers: only fresh, valid data is sent, so the server times out anything lost.
        if now.timeIntervalSince(skeletonReceived) < 0.3 {
            for pose in skeleton.trackers where pose.isValid && settings.enabled.contains(pose.point) {
                let assigned = status.trackers[pose.point]?.bodyPart ?? .none
                udp?.send(SlimeVRAdapter.message(pose, assigned: assigned).data)
                var history = sentHistory[pose.point, default: []]
                history.append((now, pose.position))
                history.removeAll { now.timeIntervalSince($0.0) > 1.5 }
                sentHistory[pose.point] = history
            }
        }
        status.packetsSent = udp?.sent ?? 0
        if now.timeIntervalSince(rateSample.date) >= 1 {
            status.packetRate = Double(status.packetsSent - rateSample.count) / now.timeIntervalSince(rateSample.date)
            rateSample = (now, status.packetsSent)
        }
        if let e = udp?.lastError { status.error = e }

        // API: poll twice a second; reopen if silent.
        if tick % max(1, Int(rate / 2)) == 0 {
            if let socket {
                socket.send(.data(SolarXR.pollRequest())) { _ in }
                let lastHeard = max(status.lastResponse ?? .distantPast, socketOpened)
                if now.timeIntervalSince(lastHeard) > 4 {
                    closeSocket()
                    socketOpened = now
                }
            } else if now.timeIntervalSince(socketOpened) > 2 {
                openSocket()
            }
        }
        if let last = status.lastResponse, now.timeIntervalSince(last) > 3 {
            status.state = .lost
            status.trackers = [:]
        }
        return rate
    }

    private func handle(_ data: Data) {
        guard let list = SolarXR.trackers(in: data) else { return }
        status.lastResponse = Date()
        status.error = nil
        status.trackers = match(list)
        status.state = status.receivingCount > 0 ? .connected : .serverReachable
        if settings.autoAssign { assignMissing() }
    }

    /// Finds this app's trackers: by the name given at assignment, else by echoed position.
    private func match(_ list: [ServerTracker]) -> [TrackerPoint: ServerTracker] {
        var result: [TrackerPoint: ServerTracker] = [:]
        var used = Set<Int>()
        let candidates = list.enumerated().filter { $0.element.isComputed }
        for point in settings.enabled {
            if let c = candidates.first(where: { $0.element.customName == SlimeVRAdapter.customName(point) }) {
                result[point] = c.element
                used.insert(c.offset)
            }
        }
        for point in settings.enabled where result[point] == nil {
            guard let history = sentHistory[point] else { continue }
            var best: (Int, ServerTracker, Float)?
            for c in candidates where !used.contains(c.offset) && c.element.displayName.hasPrefix("VMC Tracker")
                && c.element.customName?.hasPrefix("OFBT ") != true {
                guard let p = c.element.position else { continue }
                let distance = history.map { simd_distance($0.1, p) }.min() ?? .infinity
                if distance < 0.02 && distance < (best?.2 ?? .infinity) { best = (c.offset, c.element, distance) }
            }
            if let best { result[point] = best.1; used.insert(best.0) }
        }
        return result
    }

    private func assignMissing() {
        let now = Date()
        for (point, tracker) in status.trackers {
            let part = settings.part(point)
            let named = tracker.customName == SlimeVRAdapter.customName(point)
            // Name every tracker once; only assign a body position if it has none, so changes
            // made in the SlimeVR window are respected.
            guard !named || tracker.bodyPart == .none else { continue }
            if let last = lastAssignRequest[point], now.timeIntervalSince(last) < 2 { continue }
            lastAssignRequest[point] = now
            let target = tracker.bodyPart == .none ? part : tracker.bodyPart
            socket?.send(.data(SolarXR.assignRequest(tracker, part: target, name: SlimeVRAdapter.customName(point)))) { _ in }
        }
    }

    /// Re-sends the app's body assignments, replacing whatever is set on the server.
    public func applyAssignments(_ newSettings: SlimeVRSettings) {
        settings = newSettings
        for (point, tracker) in status.trackers {
            socket?.send(.data(SolarXR.assignRequest(tracker, part: settings.part(point),
                                                     name: SlimeVRAdapter.customName(point)))) { _ in }
        }
    }
}
