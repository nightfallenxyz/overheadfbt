import Foundation
import simd

public struct VRChatSettings: Codable, Equatable, Sendable {
    public var host = ""
    public var port: UInt16 = 9000
    public var rate: Double = 30
    public var assignment: [Int: TrackerPoint] = VRChatOSC.defaultAssignment
    /// Send where the head is, so VRChat moves the trackers onto the avatar.
    /// Optional so settings saved by earlier builds still load; nil means on.
    public var alignToHead: Bool?
    /// The person's height, used for the head estimate and the standing calibration pose.
    public var height: Float?
    /// The calibration's "Rotate VR space", so the standing pose turns with it.
    public var yawDegrees: Float?
    /// Standing mode sends live poses, so no artificial standing pose is needed.
    public var standing: Bool?
    public init() {}
}

public struct VRChatStatus: Sendable {
    public var running = false
    public var packetsSent = 0
    public var error: String?
    public var activeTrackers = 0
    public init() {}
}

/// Sends the latest skeleton to VRChat at a fixed rate. OSC is one-way: nothing confirms reception.
public final class VRChatConnection: @unchecked Sendable {
    private let queue = DispatchQueue(label: "vrchat")
    private var timer: DispatchSourceTimer?
    private var sender: UDPSender?
    private var settings = VRChatSettings()
    private var skeleton = Skeleton()
    private var received = Date.distantPast
    private var active = 0
    private var standingUntil = Date.distantPast
    private var faceForward = false
    private var bridge = TrackerBridge()

    public init() {}

    public func start(_ settings: VRChatSettings) {
        queue.sync {
            stopLocked()
            self.settings = settings
            sender = UDPSender(host: settings.host, port: settings.port)
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: 1 / max(1, min(60, settings.rate)))
            timer.setEventHandler { [weak self] in self?.tick() }
            self.timer = timer
            timer.resume()
        }
    }

    private func stopLocked() {
        timer?.cancel(); timer = nil
        sender?.close(); sender = nil
        active = 0
    }

    public func stop() { queue.sync { stopLocked() } }

    /// Sends an upright pose for a while, so VRChat's "Calibrate FBT" can be done standing.
    public func sendStandingPose(seconds: Double) {
        queue.async { [self] in
            if settings.standing != true { standingUntil = Date().addingTimeInterval(seconds) }
            faceForward = true
        }
    }

    public func update(_ skeleton: Skeleton) {
        queue.async { [self] in self.skeleton = skeleton; received = Date() }
    }

    private func tick() {
        let height = settings.height ?? 1.7
        let standing = Date() < standingUntil
        guard standing || Date().timeIntervalSince(received) < 0.3 else { active = 0; return }
        let live = bridge.apply(skeleton, at: Date().timeIntervalSinceReferenceDate)
        var messages = VRChatOSC.messages(skeleton: standing ? VRChatOSC.standingPose(height: height, yawDegrees: settings.yawDegrees ?? 0) : live,
                                          assignment: settings.assignment,
                                          sendHeadReference: standing || settings.alignToHead != false, height: height)
        if faceForward {
            // A single rotation message turns the tracker space to where the headset faces.
            // Live standing trackers face the camera, which is identity.
            let facing = settings.standing == true ? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
                : VRChatOSC.standingRotation(yawDegrees: settings.yawDegrees ?? 0)
            let e = VRChatOSC.eulerDegrees(VRChatOSC.unityRotation(facing))
            messages.append(OSCMessage("/tracking/trackers/head/rotation", [.float(e.x), .float(e.y), .float(e.z)]))
            faceForward = false
        }
        active = messages.filter { $0.address.hasSuffix("/rotation") }.count
        for m in messages { sender?.send(m.data) }
    }

    public var status: VRChatStatus {
        queue.sync {
            var s = VRChatStatus()
            s.running = timer != nil
            s.packetsSent = sender?.sent ?? 0
            s.error = sender?.lastError
            s.activeTrackers = active
            return s
        }
    }
}
