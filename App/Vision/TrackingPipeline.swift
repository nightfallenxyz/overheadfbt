import CoreMedia
import Foundation
import ImageIO
import QuartzCore
import OverheadCore

struct PipelineStats: Equatable {
    var cameraFPS: Double = 0
    var inferenceFPS: Double = 0
    var latencyMS: Double = 0
    var use3D = false
    var thermal = "Normal"
}

/// Runs on the camera queue: pose detection, tracking and recording. One frame at a time.
final class TrackingPipeline: @unchecked Sendable {
    private let lock = NSLock()
    private let estimator = PoseEstimator()
    private var engine = TrackingEngine()
    private var use3D = true
    private var fieldOfView: Float?
    private var turn = 0
    private var misses = 0
    private var writer: SessionWriter?
    private var frame = 0
    private var cameraCount = 0
    private var inferenceCount = 0
    private var windowStart = CACurrentMediaTime()
    private var stats = PipelineStats()
    private var hint: [JointName: Float] = [:]
    private var hintTime: TimeInterval = 0
    var onSkeleton: ((Skeleton, PipelineStats) -> Void)?

    func apply(_ config: AppConfiguration) {
        lock.lock(); defer { lock.unlock() }
        engine.calibration = config.calibration
        engine.calibration.fieldOfView = fieldOfView
        engine.lowerBodyOnly = config.lowerBodyOnly == true
        if engine.filter.minCutoff != config.minCutoff { engine.filter.minCutoff = config.minCutoff }
        if engine.filter.beta != config.beta { engine.filter.beta = config.beta }
        engine.filter.minimumConfidence = config.minimumConfidence
        use3D = config.use3D
    }

    func setFieldOfView(_ degrees: Float) {
        lock.lock(); defer { lock.unlock() }
        fieldOfView = degrees
        engine.calibration.fieldOfView = degrees
    }

    func setOrientationOverride(_ value: BodyOrientation?) {
        lock.lock(); defer { lock.unlock() }
        engine.orientationOverride = value
    }

    func reset() {
        lock.lock(); defer { lock.unlock() }
        engine.reset()
        hint = [:]
    }

    func startRecording(url: URL, calibration: BedCalibration) throws {
        let w = try SessionWriter(url: url, header: RecordingHeader(calibration: calibration))
        lock.lock(); writer = w; lock.unlock()
    }

    func stopRecording() {
        lock.lock(); defer { lock.unlock() }
        writer?.close()
        writer = nil
    }

    func process(_ sample: CMSampleBuffer) {
        guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        process(buffer, captured: CMSampleBufferGetPresentationTimeStamp(sample).seconds)
    }

    /// - Parameter captured: host-clock capture time. For streamed frames, the time they arrived,
    ///   because the two phones' clocks are unrelated.
    func process(_ buffer: CVPixelBuffer, captured: Double) {
        frame += 1
        cameraCount += 1
        let thermal = ProcessInfo.processInfo.thermalState
        let divider: Int
        switch thermal {
        case .serious: divider = 2; stats.thermal = "Hot: half rate"
        case .critical: divider = 4; stats.thermal = "Critical: quarter rate"
        default: divider = 1; stats.thermal = "Normal"
        }
        let now = CACurrentMediaTime()
        if now - windowStart >= 1 {
            stats.cameraFPS = Double(cameraCount) / (now - windowStart)
            stats.inferenceFPS = Double(inferenceCount) / (now - windowStart)
            cameraCount = 0; inferenceCount = 0; windowStart = now
        }
        if frame % divider != 0 { return }

        lock.lock()
        var calibration = engine.calibration
        let lowerBody = engine.lowerBodyOnly
        let wants3D = !lowerBody && use3D && thermal != .serious && thermal != .critical
        lock.unlock()
        calibration.imageAspect = Float(CVPixelBufferGetWidth(buffer)) / Float(CVPixelBufferGetHeight(buffer))
        var orientation = PoseEstimator.orientation(headDirection: calibration.headDirection)
        if lowerBody {
            // At an angle the calibrated rotation may not be the one Vision reads best.
            let all: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
            orientation = all[((all.firstIndex(of: orientation) ?? 0) + turn) % all.count]
        }
        let observations = estimator.detect2D(buffer, orientation: orientation, lowerBody: lowerBody)
        if lowerBody {
            let legs = TrackingEngine.lowerBodyJoints.filter { (observations[$0]?.confidence ?? 0) > 0.2 }.count
            misses = legs >= 4 ? 0 : misses + 1
            if misses >= 8 { turn = (turn + 1) % 4; misses = 0 }
        }
        if wants3D && frame % 6 == 0 && !observations.isEmpty {
            hint = estimator.detectHeights(buffer, orientation: orientation)
            hintTime = now
        }
        if now - hintTime > 0.5 { hint = [:] }
        inferenceCount += 1
        stats.use3D = !hint.isEmpty

        lock.lock()
        let skeleton = engine.update(observations: observations, depthHint: hint, at: now)
        let age = CMClockGetTime(CMClockGetHostTimeClock()).seconds - captured
        stats.latencyMS = max(0, age * 1000)
        try? writer?.append(RecordedFrame(skeleton: skeleton, cameraFPS: stats.cameraFPS,
                                          inferenceFPS: stats.inferenceFPS, latencyMS: stats.latencyMS))
        lock.unlock()
        onSkeleton?(skeleton, stats)
    }
}
