import Foundation
import simd

/// VRChat OSC trackers: https://docs.vrchat.com/docs/osc-trackers
/// Unity space (left-handed, +y up, metres); Euler degrees applied Z, then X, then Y.
public enum VRChatOSC {
    public static func unityPosition(_ p: SIMD3<Float>) -> SIMD3<Float> { [p.x, p.y, -p.z] }

    public static func unityRotation(_ q: simd_quatf) -> simd_quatf {
        simd_quatf(ix: -q.imag.x, iy: -q.imag.y, iz: q.imag.z, r: q.real)
    }

    public static func eulerDegrees(_ q: simd_quatf) -> SIMD3<Float> {
        let m = simd_float3x3(simd_normalize(q))
        // R = Ry · Rx · Rz, and m[column][row].
        let sx = max(-1, min(1, -m[2][1]))
        let x = asin(sx)
        let y: Float, z: Float
        if abs(sx) < 0.9999 {
            y = atan2(m[2][0], m[2][2])
            z = atan2(m[0][1], m[1][1])
        } else {
            y = atan2(-m[0][2], m[0][0])
            z = 0
        }
        return SIMD3(x, y, z) * (180 / .pi)
    }

    private static func floats(_ v: SIMD3<Float>) -> [OSCArgument] { [.float(v.x), .float(v.y), .float(v.z)] }

    /// - Parameter assignment: tracker slot (1...8) to body point.
    public static func messages(skeleton: Skeleton, assignment: [Int: TrackerPoint], sendHeadReference: Bool,
                                height: Float = 1.7) -> [OSCMessage] {
        var out: [OSCMessage] = []
        for slot in assignment.keys.sorted() where (1...8).contains(slot) {
            guard let point = assignment[slot], let t = skeleton.tracker(point), t.isValid else { continue }
            out.append(OSCMessage("/tracking/trackers/\(slot)/position", floats(unityPosition(t.position))))
            out.append(OSCMessage("/tracking/trackers/\(slot)/rotation", floats(eulerDegrees(unityRotation(t.rotation)))))
        }
        if sendHeadReference, let head = headPosition(skeleton, height: height) {
            out.append(OSCMessage("/tracking/trackers/head/position", floats(unityPosition(head))))
        }
        return out
    }

    /// Where the head is, worked out from the hips. The detected head is too unsteady: VRChat
    /// shifts every tracker by this point, without smoothing.
    public static func headPosition(_ skeleton: Skeleton, height: Float) -> SIMD3<Float>? {
        guard let waist = skeleton.tracker(.waist) else { return nil }
        return waist.position + waist.rotation.act([0, 1, 0]) * (0.4 * height)
    }

    /// Someone standing upright, feet on the floor.
    ///
    /// They face the way the feet point when lying down (+z of the bed, turned with the VR space):
    /// lying back from that stance puts the head at the head of the bed. Facing the other way
    /// turns the lying body 180 degrees against the headset.
    public static func standingPose(height h: Float, yawDegrees: Float = 0) -> Skeleton {
        let facing = standingRotation(yawDegrees: yawDegrees)
        let hip = 0.53 * h, knee = 0.285 * h, ankle = 0.045 * h, side = 0.055 * h
        let places: [(TrackerPoint, SIMD3<Float>)] = [
            (.head, [0, 0.93 * h, 0]), (.chest, [0, 0.72 * h, 0]), (.waist, [0, hip, 0]),
            (.leftKnee, [-side, knee, 0]), (.rightKnee, [side, knee, 0]),
            (.leftFoot, [-side, ankle, 0]), (.rightFoot, [side, ankle, 0]),
            (.leftElbow, [-0.11 * h, 0.63 * h, 0]), (.rightElbow, [0.11 * h, 0.63 * h, 0])
        ]
        return Skeleton(trackers: places.map {
            TrackerPose(point: $0.0, position: facing.act($0.1), rotation: facing, confidence: 1, timestamp: 0)
        })
    }

    public static func standingRotation(yawDegrees: Float) -> simd_quatf {
        simd_quatf(angle: (yawDegrees + 180) * .pi / 180, axis: [0, 1, 0])
    }

    public static let defaultAssignment: [Int: TrackerPoint] = [
        1: .waist, 2: .chest, 3: .leftFoot, 4: .rightFoot,
        5: .leftKnee, 6: .rightKnee, 7: .leftElbow, 8: .rightElbow
    ]
}
