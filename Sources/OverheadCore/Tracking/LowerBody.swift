import Foundation
import simd

/// Lower-body tracking for angled cameras.
///
/// Each detection is a ray from the camera. A joint is placed where that ray is one limb length
/// from its parent. Two such places can exist, so the whole leg is chosen together, preferring
/// the previous frame and, failing that, the one closest to the mattress.
extension TrackingEngine {
    public static let lowerBodyJoints: [JointName] = [
        .pelvis, .leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle
    ]

    private struct Ray {
        var camera: SIMD3<Float>
        var direction: SIMD3<Float>

        /// The point on the ray at `height` above the mattress.
        func point(height: Float) -> SIMD3<Float> {
            camera + direction * ((camera.y - height) / camera.y)
        }

        /// Places on the ray that are `length` from `parent`, never below the resting height.
        func candidates(from parent: SIMD3<Float>, length: Float, rest: Float) -> [SIMD3<Float>] {
            let m = camera - parent
            let a = simd_length_squared(direction)
            let b = simd_dot(direction, m)
            let disc = b * b - a * (simd_length_squared(m) - length * length)
            let root = disc > 0 ? sqrt(disc) : 0
            let solutions = disc > 0 ? [(-b - root) / a, (-b + root) / a] : [-b / a]
            return solutions.map { s in
                point(height: min(max(camera.y * (1 - s), rest), camera.y * 0.8))
            }
        }
    }

    private func ray(_ image: SIMD2<Float>, camera: SIMD3<Float>) -> Ray? {
        guard let g = calibration.imageToBed?.apply(image) else { return nil }
        return Ray(camera: camera, direction: SIMD3<Float>(g.x, 0, g.y) - camera)
    }

    private func change(_ name: JointName, _ height: Float) -> Float {
        previousHeight[name].map { abs($0 - height) } ?? 0
    }

    private func hips(_ left: Ray?, _ right: Ray?, width: Float) -> (SIMD3<Float>?, SIMD3<Float>?) {
        let rest = Self.restHeight(.leftHip)
        if let forced = orientationOverride?.roll {
            let middle = rest + abs(sin(forced)) * width / 2
            return (left?.point(height: middle - sin(forced) * width / 2),
                    right?.point(height: middle + sin(forced) * width / 2))
        }
        guard let left, let right else {
            return (left?.point(height: rest), right?.point(height: rest))
        }
        // One hip rests on the mattress; the other is one hip width away from it.
        var best: (SIMD3<Float>, SIMD3<Float>)?
        var bestCost = Float.infinity
        func consider(_ l: SIMD3<Float>, _ r: SIMD3<Float>) {
            let cost = abs(simd_distance(l, r) - width) + 0.5 * (change(.leftHip, l.y) + change(.rightHip, r.y))
                + 0.1 * (l.y + r.y - 2 * rest)
            if cost < bestCost { bestCost = cost; best = (l, r) }
        }
        let l = left.point(height: rest), r = right.point(height: rest)
        for other in right.candidates(from: l, length: width, rest: rest) { consider(l, other) }
        for other in left.candidates(from: r, length: width, rest: rest) { consider(other, r) }
        return (best?.0, best?.1)
    }

    private func leg(hip: SIMD3<Float>, knee: Ray?, ankle: Ray?, names: (JointName, JointName),
                     proportions p: BodyProportions) -> (SIMD3<Float>?, SIMD3<Float>?) {
        guard let knee else { return (nil, nil) }
        let kneeRest = Self.restHeight(names.0), ankleRest = Self.restHeight(names.1)
        var best: (SIMD3<Float>?, SIMD3<Float>?) = (nil, nil)
        var bestCost = Float.infinity
        for k in knee.candidates(from: hip, length: p.thigh, rest: kneeRest) {
            let kneeCost = abs(simd_distance(hip, k) - p.thigh) + 0.5 * change(names.0, k.y)
                + 0.05 * (k.y - kneeRest)
            let ankles = ankle?.candidates(from: k, length: p.shin, rest: ankleRest) ?? []
            if ankles.isEmpty, kneeCost < bestCost { bestCost = kneeCost; best = (k, nil) }
            for a in ankles {
                let cost = kneeCost + abs(simd_distance(k, a) - p.shin) + 0.5 * change(names.1, a.y)
                    + 0.1 * (a.y - ankleRest)
                if cost < bestCost { bestCost = cost; best = (k, a) }
            }
        }
        return best
    }

    mutating func updateLowerBody(_ obs: [JointName: Observation2D], at time: TimeInterval) -> Skeleton {
        let camera = calibration.cameraPosition
        let prop = calibration.effectiveProportions
        func rayFor(_ n: JointName) -> Ray? { obs[n].flatMap { ray($0.point, camera: camera) } }

        var measured: [JointName: SIMD3<Float>] = [:]
        let (lh, rh) = hips(rayFor(.leftHip), rayFor(.rightHip), width: prop.hipWidth)
        measured[.leftHip] = lh
        measured[.rightHip] = rh
        if let lh, let rh { measured[.pelvis] = (lh + rh) / 2 }
        if let lh {
            (measured[.leftKnee], measured[.leftAnkle]) = leg(hip: lh, knee: rayFor(.leftKnee), ankle: rayFor(.leftAnkle),
                                                              names: (.leftKnee, .leftAnkle), proportions: prop)
        }
        if let rh {
            (measured[.rightKnee], measured[.rightAnkle]) = leg(hip: rh, knee: rayFor(.rightKnee), ankle: rayFor(.rightAnkle),
                                                                names: (.rightKnee, .rightAnkle), proportions: prop)
        }

        var joints: [JointName: Joint] = [:]
        for n in JointName.allCases {
            var position = measured[n]
            if let p = position, !calibration.contains(p) { position = nil }
            if let p = position { previousHeight[n] = p.y }
            var seen = obs[n]
            if n == .pelvis, let l = obs[.leftHip], let r = obs[.rightHip] {
                seen = Observation2D((l.point + r.point) / 2, min(l.confidence, r.confidence))
            }
            let used = Self.lowerBodyJoints.contains(n)
            let joint = Joint(name: n, position2D: used ? seen?.point : nil, position3D: position,
                              confidence: position == nil ? 0 : seen?.confidence ?? 0)
            joints[n] = filter.apply(joint, at: time)
        }
        var skeleton = Skeleton(joints: joints, timestamp: time)

        // The torso is not tracked, but if it is visible it gives the direction of the spine.
        var shoulders = obs[.neck]?.point
        if shoulders == nil, let l = obs[.leftShoulder], let r = obs[.rightShoulder] { shoulders = (l.point + r.point) / 2 }
        if let pelvis = skeleton.point(.pelvis), let image = shoulders, let r = ray(image, camera: camera) {
            let d = pelvis - r.point(height: Self.restHeight(.neck))
            if simd_length(d) > 0.2 { spineDown = simd_normalize(d) }
        }

        if let forced = orientationOverride?.roll {
            roll = forced
        } else if let l = skeleton.point(.leftHip), let r = skeleton.point(.rightHip) {
            let up = simd_normalize(SIMD3<Float>(-spineDown.x, 0, -spineDown.z))
            let across = l - r
            let target = atan2(-across.y, simd_dot(across, simd_cross(up, [0, 1, 0])))
            roll += atan2(sin(target - roll), cos(target - roll)) * 0.25
        }
        skeleton.orientation = orientationOverride ?? BodyOrientation.classify(roll: roll)
        skeleton.trackers = lowerBodyTrackers(for: skeleton, at: time)
        return skeleton
    }

    private mutating func lowerBodyTrackers(for s: Skeleton, at time: TimeInterval) -> [TrackerPose] {
        guard let pelvis = s.point(.pelvis) else { return [] }
        let torso = Self.frame(down: spineDown, roll: roll)
        var result: [TrackerPose] = []

        func add(_ point: TrackerPoint, _ position: SIMD3<Float>, _ rotation: simd_quatf, _ names: [JointName]) {
            var q = rotation
            if let previous = rotations[point] { q = simd_slerp(previous, q, 0.6) }
            rotations[point] = q
            result.append(TrackerPose(point: point, position: calibration.toWorld(position),
                                      rotation: simd_normalize(calibration.worldRotation * q),
                                      confidence: names.map { s.joints[$0]?.confidence ?? 0 }.min() ?? 0,
                                      timestamp: time))
        }
        func limb(_ a: JointName, _ b: JointName, parent: simd_quatf, point: TrackerPoint) -> simd_quatf? {
            guard let p = s.point(a), let c = s.point(b), simd_distance(p, c) > 0.03 else { return nil }
            let q = Self.swing(parent, to: simd_normalize(c - p))
            add(point, c, q, [a, b])
            return q
        }

        add(.waist, pelvis, torso, [.pelvis])
        if let thigh = limb(.leftHip, .leftKnee, parent: torso, point: .leftKnee) {
            _ = limb(.leftKnee, .leftAnkle, parent: thigh, point: .leftFoot)
        }
        if let thigh = limb(.rightHip, .rightKnee, parent: torso, point: .rightKnee) {
            _ = limb(.rightKnee, .rightAnkle, parent: thigh, point: .rightFoot)
        }
        return result
    }
}
