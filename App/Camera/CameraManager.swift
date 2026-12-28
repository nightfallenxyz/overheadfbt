import AVFoundation
import SwiftUI

final class CameraManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let frameQueue = DispatchQueue(label: "camera.frames", qos: .userInitiated)
    var onFrame: ((CMSampleBuffer) -> Void)?
    private var writer: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private var device: AVCaptureDevice?
    /// Degrees along the long side of the frame, for the active format.
    var fieldOfView: Float? { device?.activeFormat.videoFieldOfView }

    static func requestAccess() async -> Bool {
        if AVCaptureDevice.authorizationStatus(for: .video) == .authorized { return true }
        return await AVCaptureDevice.requestAccess(for: .video)
    }

    enum CameraError: LocalizedError {
        case unavailable
        var errorDescription: String? { "That camera is not available on this device." }
    }

    func start(lens: Lens) throws {
        let device: AVCaptureDevice?
        switch lens {
        case .ultraWide:
            device = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        case .wide: device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        case .front: device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        }
        guard let device else { throw CameraError.unavailable }
        let input = try AVCaptureDeviceInput(device: device)
        self.device = device

        session.beginConfiguration()
        defer {
            session.commitConfiguration()
            sessionQueue.async { [session] in session.startRunning() }
        }
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        session.sessionPreset = .hd1280x720
        guard session.canAddInput(input) else { throw CameraError.unavailable }
        session.addInput(input)
        output.alwaysDiscardsLateVideoFrames = true // never queue stale frames
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        output.setSampleBufferDelegate(self, queue: frameQueue)
        guard session.canAddOutput(output) else { throw CameraError.unavailable }
        session.addOutput(output)
        if let connection = output.connection(with: .video) {
            if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
        }
        if (try? device.lockForConfiguration()) != nil {
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
            // Dim rooms may drop to 20 fps for a brighter, less noisy picture.
            device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 20)
            if device.isLowLightBoostSupported { device.automaticallyEnablesLowLightBoostWhenAvailable = true }
            device.unlockForConfiguration()
        }
    }

    func stop() {
        stopVideo()
        sessionQueue.async { [session] in session.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        record(sampleBuffer)
        onFrame?(sampleBuffer)
    }

    // MARK: Opt-in raw video

    func startVideo(url: URL) {
        frameQueue.async { [self] in
            guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 720, AVVideoHeightKey: 1280
            ])
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { return }
            writer.add(input)
            self.writer = writer
            writerInput = input
        }
    }

    private func record(_ buffer: CMSampleBuffer) {
        guard let writer, let writerInput else { return }
        if writer.status == .unknown {
            guard writer.startWriting() else { return }
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(buffer))
        }
        if writer.status == .writing && writerInput.isReadyForMoreMediaData { writerInput.append(buffer) }
    }

    func stopVideo() {
        frameQueue.async { [self] in
            writerInput?.markAsFinished()
            if writer?.status == .writing { writer?.finishWriting {} }
            writer = nil
            writerInput = nil
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let c = preview.connection else { return }
            if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
            if c.isVideoMirroringSupported {
                c.automaticallyAdjustsVideoMirroring = false
                c.isVideoMirrored = false
            }
        }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.preview.session = session
        view.preview.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) { view.setNeedsLayout() }
}
