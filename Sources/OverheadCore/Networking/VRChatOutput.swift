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
    public static func messages(skeleton: Skeleton, assignment: [Int: TrackerPoint], sendHeadReference: Bool) -> [OSCMessage] {
        var out: [OSCMessage] = []
        for slot in assignment.keys.sorted() where (1...8).contains(slot) {
            guard let point = assignment[slot], let t = skeleton.tracker(point), t.isValid else { continue }
            out.append(OSCMessage("/tracking/trackers/\(slot)/position", floats(unityPosition(t.position))))
            out.append(OSCMessage("/tracking/trackers/\(slot)/rotation", floats(eulerDegrees(unityRotation(t.rotation)))))
        }
        if sendHeadReference, let head = skeleton.tracker(.head) {
            out.append(OSCMessage("/tracking/trackers/head/position", floats(unityPosition(head.position))))
        }
        return out
    }

    public static let defaultAssignment: [Int: TrackerPoint] = [
        1: .waist, 2: .chest, 3: .leftFoot, 4: .rightFoot,
        5: .leftKnee, 6: .rightKnee, 7: .leftElbow, 8: .rightElbow
    ]
}
