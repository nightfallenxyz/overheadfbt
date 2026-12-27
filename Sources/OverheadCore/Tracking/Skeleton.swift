import Foundation
import simd

public enum JointName: String, CaseIterable, Codable, Sendable {
    case head, neck
    case leftShoulder, rightShoulder, leftElbow, rightElbow, leftWrist, rightWrist
    case spine, pelvis, leftHip, rightHip
    case leftKnee, rightKnee, leftAnkle, rightAnkle
}

public let skeletonBones: [(JointName, JointName)] = [
    (.head, .neck), (.neck, .spine), (.spine, .pelvis),
    (.neck, .leftShoulder), (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist),
    (.neck, .rightShoulder), (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
    (.pelvis, .leftHip), (.leftHip, .leftKnee), (.leftKnee, .leftAnkle),
    (.pelvis, .rightHip), (.rightHip, .rightKnee), (.rightKnee, .rightAnkle)
]

public struct Joint: Codable, Sendable {
    public let name: JointName
    /// Image coordinates, normalized, origin top-left.
    public var position2D: SIMD2<Float>?
    /// Bed coordinates in metres: +x image right, +y up from mattress, +z toward the foot of the bed.
    public var position3D: SIMD3<Float>?
    public var confidence: Float
    public var isTracked: Bool
    /// True while the value is extrapolated through a short dropout, not measured.
    public var isPredicted: Bool
    public var timestamp: TimeInterval

    public init(name: JointName, position2D: SIMD2<Float>? = nil, position3D: SIMD3<Float>? = nil,
                confidence: Float = 0, isTracked: Bool = false, isPredicted: Bool = false, timestamp: TimeInterval = 0) {
        self.name = name; self.position2D = position2D; self.position3D = position3D
        self.confidence = confidence; self.isTracked = isTracked; self.isPredicted = isPredicted
        self.timestamp = timestamp
    }
}

public enum BodyOrientation: String, Codable, CaseIterable, Sendable {
    case supine, prone, leftSide, rightSide, unknown
    public var label: String {
        switch self {
        case .supine: return "On back"
        case .prone: return "Face down"
        case .leftSide: return "On left side"
        case .rightSide: return "On right side"
        case .unknown: return "Unknown"
        }
    }
    /// Roll about the spine: 0 on back, +90° on left side, 180° face down.
    public var roll: Float? {
        switch self {
        case .supine: return 0
        case .leftSide: return .pi / 2
        case .rightSide: return -.pi / 2
        case .prone: return .pi
        case .unknown: return nil
        }
    }
    public static func classify(roll: Float) -> BodyOrientation {
        let d = atan2(sin(roll), cos(roll)) * 180 / .pi
        if abs(d) < 45 { return .supine }
        if abs(d) > 135 { return .prone }
        return d > 0 ? .leftSide : .rightSide
    }
}

public enum TrackerPoint: String, CaseIterable, Codable, Sendable, Identifiable {
    case head, chest, waist, leftKnee, rightKnee, leftFoot, rightFoot, leftElbow, rightElbow, leftWrist, rightWrist
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .head: return "Head"
        case .chest: return "Chest"
        case .waist: return "Waist"
        case .leftKnee: return "Left Knee"
        case .rightKnee: return "Right Knee"
        case .leftFoot: return "Left Foot"
        case .rightFoot: return "Right Foot"
        case .leftElbow: return "Left Elbow"
        case .rightElbow: return "Right Elbow"
        case .leftWrist: return "Left Wrist"
        case .rightWrist: return "Right Wrist"
        }
    }
}

/// One virtual tracker in the shared, calibrated VR/world space
/// (right-handed, +y up, -z forward, metres). Every output integration consumes this.
public struct TrackerPose: Codable, Sendable {
    public var point: TrackerPoint
    public var position: SIMD3<Float>
    /// Global bone rotation; identity is an upright body facing -z with the bone pointing down.
    public var rotation: simd_quatf
    public var confidence: Float
    public var isValid: Bool
    public var timestamp: TimeInterval

    public init(point: TrackerPoint, position: SIMD3<Float>, rotation: simd_quatf, confidence: Float,
                isValid: Bool = true, timestamp: TimeInterval) {
        self.point = point; self.position = position; self.rotation = rotation
        self.confidence = confidence; self.isValid = isValid; self.timestamp = timestamp
    }

    private enum Keys: String, CodingKey { case point, position, rotation, confidence, isValid, timestamp }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Keys.self)
        point = try c.decode(TrackerPoint.self, forKey: .point)
        position = try c.decode(SIMD3<Float>.self, forKey: .position)
        rotation = simd_quatf(vector: try c.decode(SIMD4<Float>.self, forKey: .rotation))
        confidence = try c.decode(Float.self, forKey: .confidence)
        isValid = try c.decode(Bool.self, forKey: .isValid)
        timestamp = try c.decode(TimeInterval.self, forKey: .timestamp)
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: Keys.self)
        try c.encode(point, forKey: .point)
        try c.encode(position, forKey: .position)
        try c.encode(rotation.vector, forKey: .rotation)
        try c.encode(confidence, forKey: .confidence)
        try c.encode(isValid, forKey: .isValid)
        try c.encode(timestamp, forKey: .timestamp)
    }
}

public struct Skeleton: Codable, Sendable {
    public var joints: [JointName: Joint]
    public var trackers: [TrackerPose]
    public var orientation: BodyOrientation
    public var timestamp: TimeInterval

    public init(joints: [JointName: Joint] = [:], trackers: [TrackerPose] = [],
                orientation: BodyOrientation = .unknown, timestamp: TimeInterval = 0) {
        self.joints = joints; self.trackers = trackers; self.orientation = orientation; self.timestamp = timestamp
    }

    public func point(_ n: JointName) -> SIMD3<Float>? {
        guard let j = joints[n], j.isTracked else { return nil }
        return j.position3D
    }
    public func tracker(_ p: TrackerPoint) -> TrackerPose? { trackers.first { $0.point == p } }
    public var missingJoints: [JointName] { JointName.allCases.filter { joints[$0]?.isTracked != true } }
}
