import CoreMedia
import Foundation
import OverheadCore
import SwiftUI
import UIKit

@MainActor
final class AppState: ObservableObject {
    @Published var config = AppConfiguration.load() { didSet { configChanged(oldValue) } }
    @Published private(set) var tracking = false
    @Published private(set) var skeleton = Skeleton()
    @Published private(set) var stats = PipelineStats()
    @Published private(set) var slime = SlimeVRStatus()
    @Published private(set) var vrchat = VRChatStatus()
    @Published private(set) var recording = false
    @Published var message: String?
    @Published var countdown: String?
    /// nil = detect automatically.
    @Published var orientationOverride: BodyOrientation? { didSet { pipeline.setOrientationOverride(orientationOverride) } }

    @Published private(set) var remoteFrame: UIImage?
    @Published private(set) var remoteStatus = ""

    let camera = CameraManager()
    private let remote = RemoteCamera()
    private let pipeline = TrackingPipeline()
    private let vrchatConnection = VRChatConnection()
    private let slimeConnection = SlimeVRConnection()
    private var statusTask: Task<Void, Never>?

    init() {
        pipeline.apply(config)
        let vr = vrchatConnection
        let slime = slimeConnection
        pipeline.onSkeleton = { [weak self] skeleton, stats in
            vr.update(skeleton)
            Task { await slime.update(skeleton) }
            Task { @MainActor in
                guard let self, self.tracking else { return }
                self.skeleton = skeleton
                self.stats = stats
            }
        }
        camera.onFrame = { [pipeline] buffer in pipeline.process(buffer) }
        remote.onFrame = { [pipeline] buffer, fov in
            pipeline.setFieldOfView(fov)
            pipeline.process(buffer, captured: CMClockGetTime(CMClockGetHostTimeClock()).seconds)
        }
        remote.onPose = { [pipeline] pose, fov in
            pipeline.setFieldOfView(fov)
            pipeline.process(pose)
        }
        remote.onPreview = { [weak self] image in
            Task { @MainActor in
                guard let self, self.tracking else { return }
                self.remoteFrame = image
            }
        }
        remote.onStatus = { [weak self] text in Task { @MainActor in self?.remoteStatus = text } }
        startOutputs()
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.vrchat = self.vrchatConnection.status
                self.slime = await self.slimeConnection.snapshot()
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    // MARK: Tracking

    func startTracking() {
        guard !tracking else { return }
        if config.remoteCamera == true {
            guard let code = config.remoteCode, !code.isEmpty else {
                message = "Enter the camera phone's pairing code in Settings."
                return
            }
            pipeline.reset()
            remote.update(pipeline.detectionSettings)
            remote.start(code: code)
            tracking = true
            UIApplication.shared.isIdleTimerDisabled = true
            return
        }
        Task {
            guard await CameraManager.requestAccess() else {
                message = "Camera access is off. Allow it in iOS Settings."
                return
            }
            do {
                pipeline.reset()
                try camera.start(lens: config.lens)
                if let degrees = camera.fieldOfView { pipeline.setFieldOfView(degrees) }
                tracking = true
                UIApplication.shared.isIdleTimerDisabled = true
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func stopTracking() {
        guard tracking else { return }
        stopRecording()
        camera.stop()
        remote.stop()
        remoteFrame = nil
        remoteStatus = ""
        tracking = false
        skeleton = Skeleton()
        stats = PipelineStats()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: Settings

    private func configChanged(_ old: AppConfiguration) {
        config.save()
        pipeline.apply(config)
        remote.update(pipeline.detectionSettings)
        if (config.remoteCamera != old.remoteCamera || config.remoteCode != old.remoteCode) && tracking {
            stopTracking()
        }
        if config.lens != old.lens && tracking { stopTracking(); startTracking() }
        if config.mode != old.mode || (config.mode == .vrchat && (config.vrchat != old.vrchat
            || config.standingMode != old.standingMode
            || config.calibration.userHeight != old.calibration.userHeight
            || config.calibration.yawDegrees != old.calibration.yawDegrees)) {
            startOutputs()
        } else if config.mode == .slimevr && config.slimevr != old.slimevr {
            let a = old.slimevr, b = config.slimevr
            if a.host != b.host || a.apiPort != b.apiPort || a.vmcPort != b.vmcPort { startOutputs() }
            else { Task { await slimeConnection.start(b) } }
        }
    }

    /// Only one network output runs at a time, so SlimeVR mode never also sends VRChat OSC.
    private func startOutputs() {
        vrchatConnection.stop()
        let mode = config.mode, slime = config.slimevr
        var vr = config.vrchat
        vr.height = config.calibration.userHeight
        vr.yawDegrees = config.calibration.yawDegrees
        vr.standing = config.standingMode == true
        if mode == .vrchat && !vr.host.isEmpty { vrchatConnection.start(vr) }
        Task {
            if mode == .slimevr && !slime.host.isEmpty { await slimeConnection.start(slime) }
            else { await slimeConnection.stop() }
        }
    }

    func reconnect() { startOutputs() }

    func sendStandingPose() { vrchatConnection.sendStandingPose(seconds: 30) }

    func applySlimeAssignments() {
        let settings = config.slimevr
        Task { await slimeConnection.applyAssignments(settings) }
    }

    // MARK: Calibration actions

    private func countDown(_ seconds: Int, _ label: String) async {
        for i in stride(from: seconds, to: 0, by: -1) {
            countdown = "\(label) in \(i)"
            AudioCue.tick()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        countdown = label
        AudioCue.done()
    }

    func captureProportions() {
        guard tracking else { message = "Start tracking first."; return }
        Task {
            await countDown(10, "Lie flat on your back")
            var samples: [[JointName: SIMD3<Float>]] = []
            for _ in 0..<40 {
                var s: [JointName: SIMD3<Float>] = [:]
                for n in JointName.allCases { if let p = skeleton.point(n), skeleton.joints[n]?.isPredicted == false { s[n] = p } }
                samples.append(s)
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            var proportions = BodyProportions(height: config.calibration.userHeight)
            proportions.fit(samples: samples)
            config.calibration.proportions = proportions
            countdown = nil
            AudioCue.done()
            message = "Body proportions saved."
        }
    }

    func setOriginUnderHips() {
        guard tracking else { message = "Start tracking first."; return }
        Task {
            await countDown(8, "Hold still")
            countdown = nil
            guard let pelvis = skeleton.point(.pelvis) else { message = "Your hips were not visible."; return }
            let rotated = config.calibration.worldRotation.act(pelvis)
            var c = config.calibration
            c.offsetX = -rotated.x
            c.offsetZ = -rotated.z
            config.calibration = c
            message = "Origin set under your hips."
        }
    }

    // MARK: Recording

    static var sessionsDirectory: URL {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Sessions")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func startRecording() {
        guard tracking, !recording else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let name = formatter.string(from: Date())
        let base = Self.sessionsDirectory
        do {
            try pipeline.startRecording(url: base.appendingPathComponent("\(name).jsonl"), calibration: config.calibration)
            if config.recordVideo && config.remoteCamera != true { camera.startVideo(url: base.appendingPathComponent("\(name).mov")) }
            recording = true
        } catch {
            message = error.localizedDescription
        }
    }

    func stopRecording() {
        guard recording else { return }
        pipeline.stopRecording()
        camera.stopVideo()
        recording = false
    }
}
