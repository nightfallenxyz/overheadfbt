import Foundation
import simd

/// A 2D detection in image coordinates (normalized, origin top-left).
public struct Observation2D: Sendable {
    public var point: SIMD2<Float>
    public var confidence: Float
    public init(_ point: SIMD2<Float>, _ confidence: Float) { self.point = point; self.confidence = confidence }
}

/// Turns pose detections into the shared skeleton and its virtual trackers.
///
/// Horizontal position comes from projecting onto the calibrated mattress. Height above the
/// mattress is an estimate: a limb that looks shorter than its calibrated length is raised.
/// Vision's 3D result, when available, is blended into that estimate.
public struct TrackingEngine: Sendable {
    public var calibration = BedCalibration()
    public var filter = SkeletonFilter()
    /// nil = automatic.
    public var orientationOverride: BodyOrientation?
    /// Track hips, knees and ankles only, with a camera that may view the bed from any angle.
    public var lowerBodyOnly = false
    /// Track someone standing in front of an upright phone instead of lying on a bed.
    public var standingMode = false
    var standing = StandingState()
    /// The last pose of each tracker relative to the waist, to bridge short losses.
    private var held: [TrackerPoint: (offset: SIMD3<Float>, pose: TrackerPose)] = [:]
    var roll: Float = 0
    var rotations: [TrackerPoint: simd_quatf] = [:]
    var previousHeight: [JointName: Float] = [:]
    var spineDown: SIMD3<Float> = [0, 0, 1]
    private var legSwaps = LegSwapCorrector()
    private var stabilizer = PoseStabilizer()
    private var sideSign: Float = 1

    public init() {}

    public mutating func reset() {
        filter.reset(); rotations = [:]; roll = 0
        previousHeight = [:]; spineDown = [0, 0, 1]
        legSwaps = LegSwapCorrector()
        stabilizer = PoseStabilizer()
        standing = StandingState(); held = [:]
    }

    /// Height of a joint's centre above the mattress when the limb rests on it.
    static func restHeight(_ n: JointName) -> Float {
        switch n {
        case .head: return 0.12
        case .neck, .spine, .pelvis, .leftHip, .rightHip, .leftShoulder, .rightShoulder: return 0.10
        case .leftKnee, .rightKnee: return 0.08
        case .leftElbow, .rightElbow: return 0.06
        case .leftWrist, .rightWrist, .leftAnkle, .rightAnkle: return 0.05
        }
    }

    /// - Parameter depthHint: height of each joint relative to the pelvis from Vision 3D, metres.
    public mutating func update(observations: [JointName: Observation2D], depthHint: [JointName: Float] = [:],
                                at time: TimeInterval) -> Skeleton {
        var skeleton = track(observations: observations, depthHint: depthHint, at: time)
        bridge(&skeleton, at: time)
        return skeleton
    }

    /// Keeps a briefly lost tracker where it was relative to the waist, for up to 1.5 seconds.
    private mutating func bridge(_ s: inout Skeleton, at time: TimeInterval) {
        let waist = s.tracker(.waist)?.position
        if let waist {
            for t in s.trackers { held[t.point] = (t.point == .waist ? t.position : t.position - waist, t) }
        }
        for (point, last) in held where s.tracker(point) == nil && time - last.pose.timestamp < 1.5 {
            guard let anchor = waist ?? held[.waist]?.pose.position else { continue }
            var pose = last.pose
            pose.position = point == .waist ? last.offset : anchor + last.offset
            pose.confidence = 0.1
            s.trackers.append(pose)
        }
    }

    private mutating func track(observations: [JointName: Observation2D], depthHint: [JointName: Float] = [:],
                                at time: TimeInterval) -> Skeleton {
        let unswapped = legSwaps.correct(observations, at: time)
        let corrected = stabilizer.apply(unswapped, aspect: calibration.imageAspect, at: time)
        if standingMode { return updateStanding(corrected, at: time) }
        if lowerBodyOnly { return updateLowerBody(corrected, at: time) }
        var obs = corrected
        func synthesize(_ name: JointName, _ a: JointName, _ b: JointName, _ t: Float) {
            guard obs[name] == nil, let p = obs[a], let q = obs[b] else { return }
            obs[name] = Observation2D(p.point + (q.point - p.point) * t, min(p.confidence, q.confidence))
        }
        synthesize(.neck, .leftShoulder, .rightShoulder, 0.5)
        synthesize(.pelvis, .leftHip, .rightHip, 0.5)
        synthesize(.spine, .neck, .pelvis, 0.5)

        let prop = calibration.effectiveProportions
        var measured: [JointName: SIMD3<Float>] = [:]
        var side = orientationOverride.flatMap { $0.roll } ?? roll
        side = abs(sin(side))

        // Torso first: heights depend only on how the body is lying.
        for n in [JointName.head, .neck, .spine, .pelvis, .leftShoulder, .rightShoulder, .leftHip, .rightHip] {
            guard let o = obs[n] else { continue }
            var h = Self.restHeight(n) + side * 0.06
            if n == .leftShoulder || n == .rightShoulder || n == .leftHip || n == .rightHip {
                // Lying on a side stacks the two shoulders and hips vertically.
                let isLeft = n == .leftShoulder || n == .leftHip
                let width = (n == .leftShoulder || n == .rightShoulder) ? prop.shoulderWidth : prop.hipWidth
                let r = orientationOverride.flatMap { $0.roll } ?? roll
                h += (isLeft ? -1 : 1) * sin(r) * width / 2 + side * width / 4
            }
            measured[n] = calibration.unproject(o.point, height: h)
        }

        // Limbs: walk outwards from the torso.
        let chains: [(JointName, JointName, Float)] = [
            (.leftHip, .leftKnee, prop.thigh), (.leftKnee, .leftAnkle, prop.shin),
            (.rightHip, .rightKnee, prop.thigh), (.rightKnee, .rightAnkle, prop.shin),
            (.leftShoulder, .leftElbow, prop.upperArm), (.leftElbow, .leftWrist, prop.forearm),
            (.rightShoulder, .rightElbow, prop.upperArm), (.rightElbow, .rightWrist, prop.forearm)
        ]
        for (parent, child, length) in chains {
            guard let o = obs[child] else { continue }
            let rest = Self.restHeight(child)
            var h = rest
            if let p = measured[parent], let flat = calibration.unproject(o.point, height: p.y) {
                let projected = simd_distance(SIMD2(flat.x, flat.z), SIMD2(p.x, p.z))
                // Only trust clear foreshortening; small shortfalls are detector noise.
                let ratio = projected / length
                let vertical = ratio < 0.9 ? sqrt(max(0, 1 - ratio * ratio)) * length : 0
                let isShin = child == .leftAnkle || child == .rightAnkle
                // A shin below a raised knee comes back down to the mattress.
                h = isShin && p.y > rest + 0.1 ? max(rest, p.y - vertical) : max(rest, p.y + vertical)
                if let hint = depthHint[child], let base = measured[.pelvis]?.y {
                    h = max(rest, h * 0.7 + (base + hint) * 0.3)
                }
            }
            measured[child] = calibration.unproject(o.point, height: h)
        }

        var joints: [JointName: Joint] = [:]
        for n in JointName.allCases {
            var position = measured[n]
            // Detections far outside the mattress are other people or false positives.
            if let p = position, !calibration.contains(p) { position = nil }
            let joint = Joint(name: n, position2D: obs[n]?.point, position3D: position,
                              confidence: position == nil ? 0 : obs[n]?.confidence ?? 0)
            joints[n] = filter.apply(joint, at: time)
        }

        var skeleton = Skeleton(joints: joints, timestamp: time)
        skeleton.orientation = updateOrientation(skeleton, observations: obs)
        skeleton.trackers = trackers(for: skeleton, at: time)
        return skeleton
    }

    private mutating func updateOrientation(_ s: Skeleton, observations: [JointName: Observation2D]) -> BodyOrientation {
        if let forced = orientationOverride, let r = forced.roll { roll = r; return forced }
        guard let neck = s.point(.neck), let pelvis = s.point(.pelvis),
              let ls = s.point(.leftShoulder), let rs = s.point(.rightShoulder) else {
            return BodyOrientation.classify(roll: roll)
        }
        var up = SIMD3<Float>(neck.x - pelvis.x, 0, neck.z - pelvis.z)
        if simd_length(up) < 0.1 { return BodyOrientation.classify(roll: roll) }
        up = simd_normalize(up)
        // Direction of the person's left when lying on their back.
        let supineLeft = simd_cross(up, [0, 1, 0])
        let across = SIMD3<Float>(ls.x - rs.x, 0, ls.z - rs.z)
        let ratio = max(-1, min(1, simd_dot(across, supineLeft) / calibration.effectiveProportions.shoulderWidth))
        var target: Float
        if ratio > 0.8 {
            target = 0
        } else if ratio < -0.8 {
            target = .pi
        } else {
            if let head = s.point(.head), observations[.head] != nil {
                let turn = simd_dot(head - neck, supineLeft)
                if abs(turn) > 0.025 { sideSign = turn > 0 ? 1 : -1 }
            }
            target = sideSign * acos(ratio)
        }
        let delta = atan2(sin(target - roll), cos(target - roll))
        roll += delta * 0.25
        return BodyOrientation.classify(roll: roll)
    }

    private mutating func trackers(for s: Skeleton, at time: TimeInterval) -> [TrackerPose] {
        guard let pelvis = s.point(.pelvis) else { return [] }
        // The neck is often out of view. Legs must not depend on it, so keep the last spine direction.
        let neck = s.point(.neck).flatMap { simd_distance($0, pelvis) > 0.1 ? $0 : nil }
        if let neck { spineDown = simd_normalize(pelvis - neck) }
        let chestRoll = roll
        let torso = Self.frame(down: spineDown, roll: chestRoll)
        var result: [TrackerPose] = []

        func conf(_ names: [JointName]) -> Float { names.map { s.joints[$0]?.confidence ?? 0 }.min() ?? 0 }
        func add(_ point: TrackerPoint, _ position: SIMD3<Float>, _ rotation: simd_quatf, _ names: [JointName]) {
            var q = rotation
            if let previous = rotations[point] { q = simd_slerp(previous, q, 0.6) }
            rotations[point] = q
            result.append(TrackerPose(point: point, position: calibration.toWorld(position),
                                      rotation: simd_normalize(calibration.worldRotation * q),
                                      confidence: conf(names), timestamp: time))
        }

        if let neck { add(.chest, simd_mix(neck, pelvis, SIMD3(repeating: 0.35)), torso, [.neck, .pelvis]) }
        add(.waist, pelvis, torso, [.pelvis])
        if let head = s.point(.head), let neck, simd_distance(head, neck) > 0.02 {
            add(.head, head, Self.swing(torso, to: simd_normalize(neck - head)), [.head, .neck])
        }
        func limb(_ a: JointName, _ b: JointName, parent: simd_quatf, point: TrackerPoint, atEnd: Bool) -> simd_quatf? {
            guard let p = s.point(a), let c = s.point(b), simd_distance(p, c) > 0.03 else { return nil }
            let q = Self.swing(parent, to: simd_normalize(c - p))
            add(point, atEnd ? c : p, q, [a, b])
            return q
        }
        if let thigh = limb(.leftHip, .leftKnee, parent: torso, point: .leftKnee, atEnd: true) {
            _ = limb(.leftKnee, .leftAnkle, parent: thigh, point: .leftFoot, atEnd: true)
        }
        if let thigh = limb(.rightHip, .rightKnee, parent: torso, point: .rightKnee, atEnd: true) {
            _ = limb(.rightKnee, .rightAnkle, parent: thigh, point: .rightFoot, atEnd: true)
        }
        if let arm = limb(.leftShoulder, .leftElbow, parent: torso, point: .leftElbow, atEnd: true) {
            _ = limb(.leftElbow, .leftWrist, parent: arm, point: .leftWrist, atEnd: true)
        }
        if let arm = limb(.rightShoulder, .rightElbow, parent: torso, point: .rightElbow, atEnd: true) {
            _ = limb(.rightElbow, .rightWrist, parent: arm, point: .rightWrist, atEnd: true)
        }
        return result
    }

    /// Body frame for a spine pointing along `down`, with the chest rolled about the spine.
    /// Roll 0 means the chest faces the ceiling.
    static func frame(down: SIMD3<Float>, roll: Float) -> simd_quatf {
        let up = -down
        var front = SIMD3<Float>(0, 1, 0) - up * up.y
        if simd_length(front) < 1e-3 { front = [0, 0, 1] }
        front = simd_normalize(front)
        let supineLeft = simd_normalize(simd_cross(up, front))
        let rolled = front * cos(roll) + supineLeft * sin(roll)
        let back = -rolled
        let right = simd_normalize(simd_cross(up, back))
        return simd_normalize(simd_quatf(simd_float3x3(columns: (right, up, simd_cross(right, up)))))
    }

    /// Rotates the parent's frame by the shortest arc so its down axis matches the bone. No twist is invented.
    static func swing(_ parent: simd_quatf, to direction: SIMD3<Float>) -> simd_quatf {
        let from = parent.act([0, -1, 0])
        if simd_dot(from, direction) < -0.999 {
            // Arms overhead: turn through the body's side plane.
            return simd_normalize(simd_quatf(angle: .pi, axis: parent.act([0, 0, 1])) * parent)
        }
        return simd_normalize(simd_quatf(from: from, to: direction) * parent)
    }
}
