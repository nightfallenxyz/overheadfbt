import Foundation
import simd

/// Cleans raw detections before they are used: removes joints no body could have, ignores brief
/// jumps and smooths jitter.
public struct PoseStabilizer: Sendable {
    /// Parent, child and the longest the pair may look, as a multiple of the torso length.
    private static let limits: [(JointName, JointName, Float)] = [
        (.neck, .head, 0.9), (.neck, .leftShoulder, 0.7), (.neck, .rightShoulder, 0.7),
        (.leftShoulder, .leftElbow, 1.2), (.leftElbow, .leftWrist, 1.2),
        (.rightShoulder, .rightElbow, 1.2), (.rightElbow, .rightWrist, 1.2),
        (.pelvis, .leftHip, 0.7), (.pelvis, .rightHip, 0.7),
        (.leftHip, .leftKnee, 1.5), (.leftKnee, .leftAnkle, 1.5),
        (.rightHip, .rightKnee, 1.5), (.rightKnee, .rightAnkle, 1.5)
    ]

    private struct Track: Sendable {
        var filter: OneEuroFilter
        var point: SIMD2<Float>
        var seen: TimeInterval
        var candidate: SIMD2<Float>?
        var held = 0
    }
    private var tracks: [JointName: Track] = [:]
    private var torso: Float?
    /// Where the neck last was relative to the pelvis, to stand in when the detected one is wrong.
    private var neckOffset: (offset: SIMD2<Float>, time: TimeInterval)?

    private var rejectedSince: TimeInterval?

    public init() {}

    /// - Parameter aspect: image width / height, so distances mean the same in both directions.
    public mutating func apply(_ observations: [JointName: Observation2D], aspect: Float,
                               at time: TimeInterval) -> [JointName: Observation2D] {
        func distance(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { simd_length((a - b) * SIMD2(aspect, 1)) }
        func middle(_ a: JointName, _ b: JointName) -> SIMD2<Float>? {
            guard let p = observations[a], let q = observations[b] else { return nil }
            return (p.point + q.point) / 2
        }
        var result = observations
        let pelvis = observations[.pelvis]?.point ?? middle(.leftHip, .rightHip)
        // The detector's own neck point is unreliable lying down, so prefer the shoulders' middle.
        var neck = middle(.leftShoulder, .rightShoulder)
        if neck != nil, let torso, let l = observations[.leftShoulder], let r = observations[.rightShoulder],
           distance(l.point, r.point) > torso * 1.1 { neck = nil }
        if let neck, let l = observations[.leftShoulder], let r = observations[.rightShoulder] {
            result[.neck] = Observation2D(neck, min(l.confidence, r.confidence))
        } else {
            neck = observations[.neck]?.point
        }
        if let n = neck, let pelvis, let torso {
            let length = distance(n, pelvis)
            let nearShoulders = [JointName.leftShoulder, .rightShoulder].allSatisfy { name in
                observations[name].map { distance(n, $0.point) < torso * 0.7 } ?? true
            }
            if length < torso * 0.5 || length > torso * 1.5 || (!nearShoulders && neckOffset != nil) {
                result[.neck] = nil
                neck = nil
                // Rejecting for this long means the learned torso length is what is wrong.
                if let since = rejectedSince, time - since > 1 { self.torso = nil; neckOffset = nil; rejectedSince = nil }
                else if rejectedSince == nil { rejectedSince = time }
            } else {
                rejectedSince = nil
            }
        }
        if neck == nil, let pelvis, let last = neckOffset, time - last.time < 1 {
            neck = pelvis + last.offset
            result[.neck] = Observation2D(pelvis + last.offset, 0.2)
        } else if let neck, let pelvis {
            neckOffset = (neck - pelvis, time)
        }
        if let neck, let pelvis {
            let length = distance(neck, pelvis)
            // The torso estimate moves slowly, so one bad frame cannot loosen the limits.
            if length > 0.05 { torso = torso.map { $0 + (min(length, $0 * 1.3) - $0) * 0.05 } ?? length }
        }
        if let torso {
            for (parent, child, limit) in Self.limits {
                let origin = parent == .neck ? neck : (parent == .pelvis ? pelvis : result[parent]?.point)
                if let origin, let c = result[child], distance(origin, c.point) > torso * limit { result[child] = nil }
            }
        }

        for (name, o) in result {
            let raw = SIMD3<Float>(o.point.x, o.point.y, 0)
            guard var track = tracks[name], time - track.seen < 0.4 else {
                var filter = OneEuroFilter(minCutoff: 1, beta: 6)
                _ = filter.filter(raw, at: time)
                tracks[name] = Track(filter: filter, point: o.point, seen: time)
                continue
            }
            // A sudden jump is held back until it has repeated in the same place.
            if distance(o.point, track.point) > (torso ?? 0.3) * 0.5 && track.held < 4 {
                if let c = track.candidate, distance(o.point, c) < (torso ?? 0.3) * 0.25 { track.held += 1 } else { track.held = 1 }
                track.candidate = o.point
                tracks[name] = track
                result[name] = Observation2D(track.point, o.confidence * 0.5)
                continue
            }
            if track.held >= 4 { track.filter.reset() }
            let smooth = track.filter.filter(raw, at: time)
            track.point = [smooth.x, smooth.y]
            track.seen = time
            track.held = 0
            track.candidate = nil
            tracks[name] = track
            result[name] = Observation2D(track.point, o.confidence)
        }
        return result
    }
}
