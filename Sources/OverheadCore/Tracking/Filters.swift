import Foundation
import simd

/// One Euro filter (Casiez et al.): an exponential smoother whose cutoff rises with speed.
public struct OneEuroFilter: Sendable {
    public var minCutoff: Float
    public var beta: Float
    public var derivativeCutoff: Float = 1
    private var value: SIMD3<Float>?
    private var derivative = SIMD3<Float>(repeating: 0)
    private var time: TimeInterval = 0

    public init(minCutoff: Float = 1.2, beta: Float = 0.8) { self.minCutoff = minCutoff; self.beta = beta }

    private func alpha(_ cutoff: Float, _ dt: Float) -> Float {
        let tau = 1 / (2 * .pi * cutoff)
        return 1 / (1 + tau / dt)
    }

    public var velocity: SIMD3<Float> { derivative }

    public mutating func filter(_ x: SIMD3<Float>, at t: TimeInterval) -> SIMD3<Float> {
        guard let previous = value else { value = x; time = t; return x }
        let dt = Float(max(t - time, 1.0 / 240))
        time = t
        let raw = (x - previous) / dt
        derivative += alpha(derivativeCutoff, dt) * (raw - derivative)
        let cutoff = minCutoff + beta * simd_length(derivative)
        let result = previous + alpha(cutoff, dt) * (x - previous)
        value = result
        return result
    }

    public mutating func reset() { value = nil; derivative = .zero }
}

/// Outlier rejection, smoothing, short-term prediction and confidence decay for every joint.
public struct SkeletonFilter: Sendable {
    public var minimumConfidence: Float = 0.2
    /// Longest dropout that is bridged by prediction.
    public var predictionWindow: TimeInterval = 0.25
    /// A single-frame jump faster than this (m/s) is treated as a detection error.
    public var maximumSpeed: Float = 6
    public var minCutoff: Float = 1.2 { didSet { states = [:] } }
    public var beta: Float = 0.8 { didSet { states = [:] } }

    private struct State: Sendable {
        var filter: OneEuroFilter
        var last: SIMD3<Float>
        var lastSeen: TimeInterval
        var confidence: Float
        var rejected = 0
    }
    private var states: [JointName: State] = [:]

    public init() {}

    public mutating func reset() { states = [:] }

    public mutating func apply(_ joint: Joint, at time: TimeInterval) -> Joint {
        var out = joint
        out.timestamp = time
        if let p = joint.position3D, joint.confidence >= minimumConfidence {
            if var s = states[joint.name], time - s.lastSeen < 0.5 {
                let dt = Float(max(time - s.lastSeen, 1.0 / 60))
                if simd_distance(p, s.last) / dt > maximumSpeed && simd_distance(p, s.last) > 0.25 && s.rejected < 3 {
                    s.rejected += 1
                    states[joint.name] = s
                    out.position3D = s.last
                    out.confidence = joint.confidence * 0.5
                    out.isTracked = true
                    out.isPredicted = true
                    return out
                }
                if s.rejected >= 3 { s.filter.reset() } // the new position persisted, accept it
                s.rejected = 0
                s.last = s.filter.filter(p, at: time)
                s.lastSeen = time
                s.confidence = joint.confidence
                states[joint.name] = s
                out.position3D = s.last
            } else {
                var f = OneEuroFilter(minCutoff: minCutoff, beta: beta)
                _ = f.filter(p, at: time)
                states[joint.name] = State(filter: f, last: p, lastSeen: time, confidence: joint.confidence)
            }
            out.isTracked = true
            out.isPredicted = false
            return out
        }
        // Occluded or missing: bridge briefly, then report it as lost.
        if let s = states[joint.name], time - s.lastSeen <= predictionWindow {
            let age = Float(time - s.lastSeen)
            var v = s.filter.velocity
            if simd_length(v) > 1 { v = simd_normalize(v) }
            out.position3D = s.last + v * age * 0.5
            out.confidence = s.confidence * (1 - age / Float(predictionWindow))
            out.isTracked = true
            out.isPredicted = true
        } else {
            out.position3D = nil
            out.isTracked = false
            out.isPredicted = false
        }
        return out
    }
}
