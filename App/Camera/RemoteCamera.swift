import CoreImage
import CoreVideo
import OverheadCore
import UIKit

/// Frames from the camera phone. Only the newest one is kept, so latency never builds up.
final class RemoteCamera: @unchecked Sendable {
    private let client = CameraStreamClient()
    private let queue = DispatchQueue(label: "remote.camera", qos: .userInitiated)
    private let context = CIContext()
    private let lock = NSLock()
    private var latest: (Data, Float)?
    private var count = 0
    var onFrame: ((CVPixelBuffer, Float) -> Void)?
    var onPose: ((PoseFrame, Float) -> Void)?
    var onPreview: ((UIImage) -> Void)?
    var onStatus: (@Sendable (String) -> Void)? {
        get { client.onStatus }
        set { client.onStatus = newValue }
    }

    init() {
        client.onFrame = { [weak self] data, fov, pose in
            guard let self else { return }
            if let pose {
                // Already detected: only the occasional preview picture needs decoding.
                self.onPose?(pose, fov)
                if !data.isEmpty, let preview = UIImage(data: data) { self.onPreview?(preview) }
            } else {
                self.receive(data, fov)
            }
        }
    }

    func start(code: String) { client.start(code: code) }

    func update(_ settings: DetectionSettings) { client.update(settings) }

    func stop() {
        client.stop()
        lock.lock(); latest = nil; lock.unlock()
    }

    private func receive(_ data: Data, _ fov: Float) {
        lock.lock()
        let idle = latest == nil
        latest = (data, fov)
        lock.unlock()
        if idle { queue.async { [weak self] in self?.drain() } }
    }

    private func drain() {
        lock.lock()
        let next = latest
        lock.unlock()
        guard let next else { return }
        autoreleasepool { process(next.0, next.1) }
        lock.lock()
        let newer = latest != nil && latest?.0 != next.0
        if !newer { latest = nil }
        lock.unlock()
        if newer { queue.async { [weak self] in self?.drain() } }
    }

    private func process(_ data: Data, _ fov: Float) {
        guard let image = CIImage(data: data) else { return }
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary
        CVPixelBufferCreate(nil, Int(image.extent.width), Int(image.extent.height),
                            kCVPixelFormatType_32BGRA, attributes, &buffer)
        guard let buffer else { return }
        context.render(image, to: buffer)
        count += 1
        if count % 2 == 0, let preview = UIImage(data: data) { onPreview?(preview) }
        onFrame?(buffer, fov)
    }
}
