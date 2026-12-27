import Foundation
import simd

/// SlimeVR body positions, numbered as SolarXR's BodyPart.
public enum SlimeBodyPart: UInt8, CaseIterable, Codable, Sendable {
    case none = 0, head = 1, neck = 2, chest = 3, waist = 4, hip = 5
    case leftUpperLeg = 6, rightUpperLeg = 7, leftLowerLeg = 8, rightLowerLeg = 9
    case leftFoot = 10, rightFoot = 11
    case leftLowerArm = 14, rightLowerArm = 15, leftUpperArm = 16, rightUpperArm = 17
    case upperChest = 22

    public var label: String {
        switch self {
        case .none: return "Unassigned"
        case .head: return "Head"
        case .neck: return "Neck"
        case .chest: return "Chest"
        case .waist: return "Waist"
        case .hip: return "Hip"
        case .leftUpperLeg: return "Left thigh"
        case .rightUpperLeg: return "Right thigh"
        case .leftLowerLeg: return "Left ankle"
        case .rightLowerLeg: return "Right ankle"
        case .leftFoot: return "Left foot"
        case .rightFoot: return "Right foot"
        case .leftLowerArm: return "Left forearm"
        case .rightLowerArm: return "Right forearm"
        case .leftUpperArm: return "Left upper arm"
        case .rightUpperArm: return "Right upper arm"
        case .upperChest: return "Upper chest"
        }
    }

    public static func defaultFor(_ p: TrackerPoint) -> SlimeBodyPart {
        switch p {
        case .head: return .head
        case .chest: return .chest
        case .waist: return .hip
        case .leftKnee: return .leftUpperLeg
        case .rightKnee: return .rightUpperLeg
        case .leftFoot: return .leftLowerLeg
        case .rightFoot: return .rightLowerLeg
        case .leftElbow: return .leftUpperArm
        case .rightElbow: return .rightUpperArm
        case .leftWrist: return .leftLowerArm
        case .rightWrist: return .rightLowerArm
        }
    }

    /// The mounting rotation SlimeVR Server multiplies onto a tracker assigned here
    /// (TrackerPosition.defaultMounting, all about +y). It is cancelled before sending.
    var serverMounting: simd_quatf {
        let degrees: Float
        switch self {
        case .none: return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        case .leftLowerArm: degrees = 90
        case .rightLowerArm: degrees = -90
        case .leftUpperArm, .leftLowerLeg: degrees = 135
        case .rightUpperArm, .rightLowerLeg: degrees = -135
        default: degrees = 180
        }
        return simd_quatf(angle: degrees * .pi / 180, axis: [0, 1, 0])
    }
}

/// Encodes trackers for SlimeVR Server's VMC input (`/VMC/Ext/Tra/Pos`), which registers one
/// tracker with position and rotation per name. No IMU data is synthesised.
public enum SlimeVRAdapter {
    public static func trackerName(_ p: TrackerPoint) -> String { "OFBT-\(p.rawValue)" }
    public static func customName(_ p: TrackerPoint) -> String { "OFBT \(p.label)" }

    /// The raw rotation the server should end up holding so the bone gets `desired`.
    public static func serverRotation(desired: simd_quatf, assigned: SlimeBodyPart) -> simd_quatf {
        simd_normalize(desired * assigned.serverMounting.inverse)
    }

    public static func message(_ t: TrackerPose, assigned: SlimeBodyPart) -> OSCMessage {
        let q = serverRotation(desired: t.rotation, assigned: assigned)
        let p = t.position
        // The server reads position (x, y, -z) and rotation (x, y, -z, -w) from the arguments.
        return OSCMessage("/VMC/Ext/Tra/Pos", [
            .string(trackerName(t.point)),
            .float(p.x), .float(p.y), .float(-p.z),
            .float(q.imag.x), .float(q.imag.y), .float(-q.imag.z), .float(-q.real)
        ])
    }
}
