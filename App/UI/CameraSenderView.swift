import CoreImage
import CoreMedia
import ImageIO
import OverheadCore
import SwiftUI
import UIKit

/// Turns this phone into the camera: frames are streamed to the other phone, nothing is processed here.
final class CameraSender: ObservableObject, @unchecked Sendable {
    @Published var status = "Off"
    let camera = CameraManager()
    private let server = CameraStreamServer()
    private let context = CIContext()
    private var fieldOfView: Float = 75

    init() {
        server.onStatus = { [weak self] text in DispatchQueue.main.async { self?.status = text } }
        camera.onFrame = { [weak self] sample in self?.send(sample) }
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
        guard server.canSend, let buffer = CMSampleBufferGetImageBuffer(sample),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return }
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        if let jpeg = context.jpegRepresentation(of: CIImage(cvPixelBuffer: buffer), colorSpace: space,
                                                 options: [quality: 0.6]) {
            server.send(jpeg, fieldOfView: fieldOfView)
        }
    }
}

struct CameraSenderView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var sender = CameraSender()
    @AppStorage("cameraCode") private var code = ""

    var body: some View {
        VStack(spacing: 12) {
            Text("Pairing code").font(.footnote)
            Text(code).font(.title.monospaced().bold()).textSelection(.enabled)
            Text(sender.status)
            CameraPreview(session: sender.camera.session)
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
            sender.start(code: code, lens: state.config.lens)
        }
        .onDisappear { sender.stop() }
        .onChange(of: state.config.lens) { _, lens in sender.stop(); sender.start(code: code, lens: lens) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { sender.stop() }
            if phase == .active && sender.status == "Off" { sender.start(code: code, lens: state.config.lens) }
        }
    }
}
