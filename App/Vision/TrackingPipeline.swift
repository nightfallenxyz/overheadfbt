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
    private let runner = PoseRunner()
    private var engine = TrackingEngine()
    private var use3D = true
    private var fieldOfView: Float?
    private var writer: SessionWriter?
    private var frame = 0
    private var cameraCount = 0
    private var inferenceCount = 0
    private var windowStart = CACurrentMediaTime()
    private var stats = PipelineStats()
    var onSkeleton: ((Skeleton, PipelineStats) -> Void)?

    func apply(_ config: AppConfiguration) {
        lock.lock(); defer { lock.unlock() }
        engine.calibration = config.calibration
        engine.calibration.fieldOfView = fieldOfView
        if engine.standingMode != (config.standingMode == true) { engine.reset() }
        engine.standingMode = config.standingMode == true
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
        let thermal = ProcessInfo.processInfo.thermalState
        let divider: Int
        switch thermal {
        case .serious: divider = 2; stats.thermal = "Hot: half rate"
        case .critical: divider = 4; stats.thermal = "Critical: quarter rate"
        default: divider = 1; stats.thermal = "Normal"
        }
        let now = tick()
        if frame % divider != 0 { return }

        lock.lock()
        var calibration = engine.calibration
        let standing = engine.standingMode
        let lowerBody = engine.lowerBodyOnly && !standing
        let wants3D = use3D && thermal != .serious && thermal != .critical
        lock.unlock()
        calibration.imageAspect = Float(CVPixelBufferGetWidth(buffer)) / Float(CVPixelBufferGetHeight(buffer))
        let preferred = standing ? .up : PoseEstimator.orientation(headDirection: calibration.headDirection)
        // Standing uses the picture's real shape for distances.
        lock.lock(); engine.calibration.imageAspect = calibration.imageAspect; lock.unlock()
        let result = runner.run(buffer, preferred: preferred, lowerBody: lowerBody, use3D: wants3D, now: now)
        finish(result.observations, hints: result.hints, captured: captured, now: now)
    }

    /// Detections already made by the camera phone.
    func process(_ pose: PoseFrame) {
        let now = tick()
        finish(pose.observations, hints: pose.hints,
               captured: CMClockGetTime(CMClockGetHostTimeClock()).seconds, now: now)
    }

    /// What a camera phone running detection should be asked to do.
    var detectionSettings: DetectionSettings {
        lock.lock(); defer { lock.unlock() }
        let orientation = engine.standingMode ? .up
            : PoseEstimator.orientation(headDirection: engine.calibration.headDirection)
        return DetectionSettings(lowerBody: engine.lowerBodyOnly && !engine.standingMode, orientation: UInt8(orientation.rawValue))
    }

    private func tick() -> TimeInterval {
        cameraCount += 1
        let now = CACurrentMediaTime()
        if now - windowStart >= 1 {
            stats.cameraFPS = Double(cameraCount) / (now - windowStart)
            stats.inferenceFPS = Double(inferenceCount) / (now - windowStart)
            cameraCount = 0; inferenceCount = 0; windowStart = now
        }
        return now
    }

    private func finish(_ observations: [JointName: Observation2D], hints: [JointName: Float],
                        captured: Double, now: TimeInterval) {
        inferenceCount += 1
        stats.use3D = !hints.isEmpty

        lock.lock()
        let skeleton = engine.update(observations: observations, depthHint: hints, at: now)
        let age = CMClockGetTime(CMClockGetHostTimeClock()).seconds - captured
        stats.latencyMS = max(0, age * 1000)
        try? writer?.append(RecordedFrame(skeleton: skeleton, cameraFPS: stats.cameraFPS,
                                          inferenceFPS: stats.inferenceFPS, latencyMS: stats.latencyMS))
        lock.unlock()
        onSkeleton?(skeleton, stats)
    }
}
