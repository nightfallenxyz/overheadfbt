import Foundation
import simd

/// Pose detections for one frame, as sent from a camera phone that does its own detection.
public struct PoseFrame: Codable, Sendable {
    private var points: [String: [Float]]
    private var heights: [String: Float]

    public init(observations: [JointName: Observation2D], hints: [JointName: Float] = [:]) {
        points = Dictionary(uniqueKeysWithValues: observations.map { ($0.key.rawValue, [$0.value.point.x, $0.value.point.y, $0.value.confidence]) })
        heights = Dictionary(uniqueKeysWithValues: hints.map { ($0.key.rawValue, $0.value) })
    }

    public var observations: [JointName: Observation2D] {
        var result: [JointName: Observation2D] = [:]
        for (key, v) in points {
            if let name = JointName(rawValue: key), v.count == 3 { result[name] = Observation2D([v[0], v[1]], v[2]) }
        }
        return result
    }

    public var hints: [JointName: Float] {
        var result: [JointName: Float] = [:]
        for (key, v) in heights { if let name = JointName(rawValue: key) { result[name] = v } }
        return result
    }
}

/// Part of a frame (normalized, origin top-left) that detection zooms into.
public struct CropRegion: Equatable, Sendable {
    public var origin: SIMD2<Float>
    public var size: SIMD2<Float>
    public static let full = CropRegion(origin: [0, 0], size: [1, 1])

    /// A box around the points with a margin, never smaller than `minimum` of the frame.
    public static func around(_ points: [SIMD2<Float>], margin: Float = 0.3, minimum: Float = 0.5) -> CropRegion {
        guard let first = points.first else { return .full }
        var low = first, high = first
        for p in points { low = simd_min(low, p); high = simd_max(high, p) }
        let size = simd_clamp((high - low) * (1 + 2 * margin), SIMD2(repeating: minimum), SIMD2(repeating: 1))
        let origin = simd_clamp((low + high - size) / 2, SIMD2<Float>.zero, SIMD2<Float>(repeating: 1) - size)
        return CropRegion(origin: origin, size: size)
    }

    /// Maps a point found inside the crop back to the whole frame.
    public func toFrame(_ p: SIMD2<Float>) -> SIMD2<Float> { origin + p * size }
}

/// Pose detectors sometimes exchange left and right legs for a few frames. This undoes a sudden
/// exchange, but gives in if it persists, so a wrong first guess cannot stick.
public struct LegSwapCorrector: Sendable {
    private static let pairs: [(JointName, JointName)] = [(.leftHip, .rightHip), (.leftKnee, .rightKnee), (.leftAnkle, .rightAnkle)]
    private var previous: [JointName: SIMD2<Float>] = [:]
    private var time: TimeInterval = 0
    private var streak = 0

    public init() {}

    public mutating func correct(_ observations: [JointName: Observation2D], at now: TimeInterval) -> [JointName: Observation2D] {
        var result = observations
        if now - time > 0.5 { previous = [:]; streak = 0 }
        var direct: Float = 0, crossed: Float = 0
        for (l, r) in Self.pairs.dropFirst() {
            guard let a = observations[l]?.point, let b = observations[r]?.point,
                  let pa = previous[l], let pb = previous[r] else { continue }
            direct += simd_distance(a, pa) + simd_distance(b, pb)
            crossed += simd_distance(a, pb) + simd_distance(b, pa)
        }
        if direct - crossed > 0.1 && crossed < direct * 0.4 && streak < 15 {
            streak += 1
            for (l, r) in Self.pairs { result[l] = observations[r]; result[r] = observations[l] }
        } else {
            streak = 0
        }
        if !result.isEmpty {
            for (name, o) in result { previous[name] = o.point }
            time = now
        }
        return result
    }
}
