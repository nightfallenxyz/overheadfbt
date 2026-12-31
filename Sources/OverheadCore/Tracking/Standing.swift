import Foundation
import simd

/// Standing tracking from one upright phone in front of the user. No bed calibration.
///
/// The torso's size in the picture gives the distance, the lower ankle gives the floor, and a limb
/// that looks shorter than it is must be pointing towards or away from the camera. Knees are taken
/// to bend forwards. World axes match bed mode: facing the camera is identity rotation.
struct StandingState: Sendable {
    var torso: Float?
    var metresPerUnit: Float?
    var originDepth: Float?
    var yaw: Float = 0
}

extension TrackingEngine {
    mutating func updateStanding(_ obs: [JointName: Observation2D], at time: TimeInterval) -> Skeleton {
        let h = calibration.userHeight
        let prop = calibration.effectiveProportions
        let aspect = calibration.imageAspect
        let focal = 0.5 / tan((calibration.fieldOfView ?? 75) * .pi / 360)
        /// Image position in units of image height, centred, x to the right and y up.
        func plane(_ n: JointName) -> SIMD2<Float>? {
            guard let p = obs[n]?.point else { return nil }
            return [(p.x - 0.5) * aspect, 0.5 - p.y]
        }
        func middle(_ a: JointName, _ b: JointName) -> SIMD2<Float>? {
            guard let p = plane(a), let q = plane(b) else { return nil }
            return (p + q) / 2
        }

        var measured: [JointName: SIMD3<Float>] = [:]
        let pelvis = middle(.leftHip, .rightHip) ?? plane(.pelvis)
        let neck = middle(.leftShoulder, .rightShoulder) ?? plane(.neck)
        let floor = [plane(.leftAnkle), plane(.rightAnkle)].compactMap { $0?.y }.min()

        if let pelvis, let neck, simd_distance(neck, pelvis) > 0.03 {
            let size = simd_distance(neck, pelvis)
            var torso = standing.torso ?? 0.29 * h
            // Standing straight, nose to ankle shows the true scale, so refine the torso length.
            if let nose = plane(.head), let floor, let knee = middle(.leftKnee, .rightKnee),
               nose.y - floor > size * 2.4, pelvis.y - knee.y > size * 0.6, knee.y - floor > size * 0.6 {
                torso += (size * 0.885 * h / (nose.y - floor) - torso) * 0.02
                torso = min(max(torso, 0.24 * h), 0.36 * h)
                standing.torso = torso
            }
            let scale = torso / size
            standing.metresPerUnit = standing.metresPerUnit.map { $0 + (scale - $0) * 0.15 } ?? scale
        }

        if let m = standing.metresPerUnit, let pelvis {
            let floor = floor ?? pelvis.y - 0.53 * h / m
            let depth = focal * m
            let origin = standing.originDepth ?? depth
            standing.originDepth = origin
            let z = depth - origin
            func flat(_ p: SIMD2<Float>) -> SIMD3<Float> { [-p.x * m, max(0.045 * h + (p.y - floor) * m, 0), z] }
            /// `forward` is -1 towards the camera when facing it.
            func child(_ name: JointName, of parent: SIMD3<Float>?, length: Float, forward: Float) -> SIMD3<Float>? {
                guard let parent, let p = plane(name) else { return nil }
                var q = flat(p)
                let seen = simd_distance(SIMD2(q.x, q.y), SIMD2(parent.x, parent.y))
                // Small shortfalls are noise, not depth.
                let hidden = seen < length * 0.93 ? sqrt(length * length - seen * seen) : 0
                q.z = parent.z + forward * hidden
                return q
            }
            let hips = flat(pelvis)
            measured[.pelvis] = hips
            if let neck { measured[.neck] = flat(neck) }
            if let head = plane(.head) { measured[.head] = flat(head) }
            for n in [JointName.leftHip, .rightHip, .leftShoulder, .rightShoulder] {
                if let p = plane(n) { measured[n] = flat(p) }
            }
            let facing: Float = cos(standing.yaw) >= 0 ? -1 : 1
            measured[.leftKnee] = child(.leftKnee, of: measured[.leftHip], length: prop.thigh, forward: facing)
            measured[.rightKnee] = child(.rightKnee, of: measured[.rightHip], length: prop.thigh, forward: facing)
            measured[.leftAnkle] = child(.leftAnkle, of: measured[.leftKnee], length: prop.shin, forward: -facing)
            measured[.rightAnkle] = child(.rightAnkle, of: measured[.rightKnee], length: prop.shin, forward: -facing)
            measured[.leftElbow] = child(.leftElbow, of: measured[.leftShoulder], length: 0.17 * h, forward: facing)
            measured[.rightElbow] = child(.rightElbow, of: measured[.rightShoulder], length: 0.17 * h, forward: facing)
            measured[.leftWrist] = child(.leftWrist, of: measured[.leftElbow], length: 0.15 * h, forward: facing)
            measured[.rightWrist] = child(.rightWrist, of: measured[.rightElbow], length: 0.15 * h, forward: facing)
        }

        var joints: [JointName: Joint] = [:]
        for n in JointName.allCases {
            let joint = Joint(name: n, position2D: obs[n]?.point, position3D: measured[n],
                              confidence: measured[n] == nil ? 0 : obs[n]?.confidence ?? 0.5)
            joints[n] = filter.apply(joint, at: time)
        }
        var skeleton = Skeleton(joints: joints, timestamp: time)

        // Facing the camera, the right hip is on the picture's left. Turned away, it swaps.
        if let l = skeleton.point(.leftHip), let r = skeleton.point(.rightHip), abs(r.x - l.x) > 0.04 {
            let target: Float = r.x > l.x ? 0 : .pi
            standing.yaw += atan2(sin(target - standing.yaw), cos(target - standing.yaw)) * 0.2
        }
        skeleton.trackers = standingTrackers(for: skeleton, at: time)
        return skeleton
    }

    private mutating func standingTrackers(for s: Skeleton, at time: TimeInterval) -> [TrackerPose] {
        guard let pelvis = s.point(.pelvis) else { return [] }
        let torso = simd_quatf(angle: standing.yaw, axis: [0, 1, 0])
        var result: [TrackerPose] = []

        func add(_ point: TrackerPoint, _ position: SIMD3<Float>, _ rotation: simd_quatf) {
            var q = rotation
            if let previous = rotations[point] { q = simd_slerp(previous, q, 0.6) }
            rotations[point] = q
            result.append(TrackerPose(point: point, position: position, rotation: simd_normalize(q),
                                      confidence: 0.8, timestamp: time))
        }
        func limb(_ a: JointName, _ b: JointName, parent: simd_quatf, point: TrackerPoint) -> simd_quatf? {
            guard let p = s.point(a), let c = s.point(b), simd_distance(p, c) > 0.03 else { return nil }
            let q = Self.swing(parent, to: simd_normalize(c - p))
            add(point, c, q)
            return q
        }

        add(.waist, pelvis, torso)
        if let thigh = limb(.leftHip, .leftKnee, parent: torso, point: .leftKnee) {
            _ = limb(.leftKnee, .leftAnkle, parent: thigh, point: .leftFoot)
        }
        if let thigh = limb(.rightHip, .rightKnee, parent: torso, point: .rightKnee) {
            _ = limb(.rightKnee, .rightAnkle, parent: thigh, point: .rightFoot)
        }
        guard !lowerBodyOnly else { return result }
        if let neck = s.point(.neck) { add(.chest, simd_mix(neck, pelvis, SIMD3(repeating: 0.35)), torso) }
        if let head = s.point(.head) { add(.head, head, torso) }
        _ = limb(.leftShoulder, .leftElbow, parent: torso, point: .leftElbow)
        _ = limb(.rightShoulder, .rightElbow, parent: torso, point: .rightElbow)
        return result
    }
}
