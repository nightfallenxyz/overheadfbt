import CoreImage
import CoreMedia
import ImageIO
import OverheadCore
import QuartzCore
import SwiftUI
import UIKit

/// Turns this phone into the camera: frames are streamed to the other phone, nothing is processed here.
final class CameraSender: ObservableObject, @unchecked Sendable {
    @Published var status = "Off"
    let camera = CameraManager()
    private let server = CameraStreamServer()
    private let context = CIContext()
    private var fieldOfView: Float = 75
    private let runner = PoseRunner()
    private let lock = NSLock()
    private var settings = DetectionSettings()
    private var detects = false
    private var sent = 0

    func setDetects(_ value: Bool) { lock.lock(); detects = value; lock.unlock() }

    init() {
        server.onStatus = { [weak self] text in DispatchQueue.main.async { self?.status = text } }
        camera.onFrame = { [weak self] sample in self?.send(sample) }
        server.onSettings = { [weak self] new in
            guard let self else { return }
            self.lock.lock(); self.settings = new; self.lock.unlock()
        }
    }

    func start(code: String, lens: Lens) {
        Task { @MainActor in
            guard await CameraManager.requestAccess() else { status = "Camera access is off. Allow it in iOS Settings."; return }
            do {
                try camera.start(lens: lens)
                fieldOfView = camera.fieldOfView ?? 75
                try server.start(code: code)
                UIApplication.shared.isIdleTimerDisabled = true
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func stop() {
        camera.stop()
        server.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        status = "Off"
    }

    private func send(_ sample: CMSampleBuffer) {
        guard server.canSend, let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        lock.lock()
        let detect = detects, wanted = settings
        lock.unlock()
        var pose: PoseFrame?
        if detect {
            let preferred = CGImagePropertyOrientation(rawValue: UInt32(wanted.orientation)) ?? .up
            let result = runner.run(buffer, preferred: preferred, lowerBody: wanted.lowerBody, use3D: true,
                                    now: CACurrentMediaTime())
            pose = PoseFrame(observations: result.observations, hints: result.hints)
        }
        sent += 1
        // With detection done here, send smaller, less frequent preview pictures.
        var jpeg = Data()
        if !detect || sent % 3 == 0, let space = CGColorSpace(name: CGColorSpace.sRGB) {
            let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
            var picture = CIImage(cvPixelBuffer: buffer)
            if detect { picture = picture.transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5)) }
            jpeg = context.jpegRepresentation(of: picture, colorSpace: space,
                                              options: [quality: detect ? 0.4 : 0.6]) ?? Data()
        }
        if pose != nil || !jpeg.isEmpty { server.send(jpeg, fieldOfView: fieldOfView, detection: pose) }
    }
}

struct CameraSenderView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var sender = CameraSender()
    @AppStorage("cameraCode") private var code = ""
    @AppStorage("cameraDetects") private var detects = false

    var body: some View {
        VStack(spacing: 12) {
            Text("Pairing code").font(.footnote)
            Text(code).font(.title.monospaced().bold()).textSelection(.enabled)
            Text(sender.status)
            CameraPreview(session: sender.camera.session)
            Toggle("Run tracking on this phone", isOn: $detects)
            Text("Turn on if this is the more powerful of the two phones.").font(.footnote)
            Picker("Lens", selection: $state.config.lens) {
                ForEach(Lens.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Text("Keep this screen open and the phone plugged in. On the other phone turn on Settings → Use another phone as the camera and type the code.")
                .font(.footnote)
        }
        .padding()
        .navigationTitle("Camera mode")
        .onAppear {
            state.stopTracking()
            if code.isEmpty { code = CameraStream.makeCode() }
            sender.setDetects(detects)
            sender.start(code: code, lens: state.config.lens)
        }
        .onChange(of: detects) { _, value in sender.setDetects(value) }
        .onDisappear { sender.stop() }
        .onChange(of: state.config.lens) { _, lens in sender.stop(); sender.start(code: code, lens: lens) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { sender.stop() }
            if phase == .active && sender.status == "Off" { sender.start(code: code, lens: state.config.lens) }
        }
    }
}
