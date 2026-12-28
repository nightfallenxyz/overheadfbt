import Foundation
import simd

/// Maps camera image points onto the mattress plane and bed space into VR/world space.
public struct BedCalibration: Codable, Equatable, Sendable {
    /// Image corners (normalized, top-left origin) in the order: head-end left, head-end right,
    /// foot-end right, foot-end left, as seen in the picture with the head end at the top.
    public var corners: [SIMD2<Float>]
    public var bedWidth: Float = 1.4
    public var bedLength: Float = 2.0
    /// Camera lens height above the mattress.
    public var cameraHeight: Float = 1.8
    /// Mattress height above the VR floor.
    public var mattressHeight: Float = 0.5
    /// Rotation and shift from bed space into VR space.
    public var yawDegrees: Float = 0
    public var offsetX: Float = 0
    public var offsetZ: Float = 0
    public var userHeight: Float = 1.7
    public var proportions: BodyProportions?
    public var imageAspect: Float = 9.0 / 16.0
    /// Camera field of view along the long side of the image, degrees. Optional so saved settings still load.
    public var fieldOfView: Float?

    public init(corners: [SIMD2<Float>] = BedCalibration.defaultCorners) { self.corners = corners }

    public static let defaultCorners: [SIMD2<Float>] = [[0.1, 0.08], [0.9, 0.08], [0.9, 0.92], [0.1, 0.92]]

    public var effectiveProportions: BodyProportions { proportions ?? BodyProportions(height: userHeight) }

    private var planeCorners: [SIMD2<Float>] {
        let w = bedWidth / 2, l = bedLength / 2
        return [[-w, -l], [w, -l], [w, l], [-w, l]]
    }

    public var imageToBed: Homography? { Homography(from: corners, to: planeCorners) }
    public var bedToImage: Homography? { Homography(from: planeCorners, to: corners) }

    /// Point on the mattress (x, z) below the lens, assuming the camera looks roughly straight down.
    public var nadir: SIMD2<Float> { imageToBed?.apply([0.5, 0.5]) ?? .zero }

    /// Lens position in bed space, recovered from the four corners, so the camera can be at any angle.
    /// Falls back to "straight above the image centre" if the corners give no usable answer.
    public var cameraPosition: SIMD3<Float> {
        let fallback = SIMD3<Float>(nadir.x, cameraHeight, nadir.y)
        let focal = 0.5 / tan((fieldOfView ?? 75) * .pi / 360)
        // Image points in focal-length units, centred on the optical axis.
        let rays = corners.map { SIMD2<Float>(($0.x - 0.5) * imageAspect, $0.y - 0.5) / focal }
        guard let h = Homography(from: planeCorners, to: rays) else { return fallback }
        let m = h.m.map { Float($0) }
        var rx = SIMD3<Float>(m[0], m[3], m[6])
        var rz = SIMD3<Float>(m[1], m[4], m[7])
        var t = SIMD3<Float>(m[2], m[5], m[8])
        let scale = (simd_length(rx) + simd_length(rz)) / 2
        guard scale > 1e-6 else { return fallback }
        rx /= scale; rz /= scale; t /= scale
        if t.z < 0 { rx = -rx; rz = -rz; t = -t }
        rx = simd_normalize(rx)
        rz = simd_normalize(rz - rx * simd_dot(rx, rz))
        let ry = simd_cross(rz, rx)
        let c = SIMD3<Float>(-simd_dot(rx, t), -simd_dot(ry, t), -simd_dot(rz, t))
        return c.y > 0.3 ? c : fallback
    }

    /// Corrects the parallax of a point that is `height` metres above the mattress.
    public func unproject(_ image: SIMD2<Float>, height: Float) -> SIMD3<Float>? {
        guard let g = imageToBed?.apply(image) else { return nil }
        let h = min(max(height, 0), cameraHeight * 0.8)
        let p = nadir + (g - nadir) * ((cameraHeight - h) / cameraHeight)
        return [p.x, h, p.y]
    }

    public var worldRotation: simd_quatf { simd_quatf(angle: yawDegrees * .pi / 180, axis: [0, 1, 0]) }

    public func toWorld(_ bed: SIMD3<Float>) -> SIMD3<Float> {
        worldRotation.act(bed) + [offsetX, mattressHeight, offsetZ]
    }

    /// True if the bed point is inside the calibrated mattress, with a margin.
    public func contains(_ p: SIMD3<Float>, margin: Float = 0.5) -> Bool {
        abs(p.x) <= bedWidth / 2 + margin && abs(p.z) <= bedLength / 2 + margin
    }

    public var isValid: Bool {
        guard corners.count == 4, bedWidth > 0.3, bedLength > 0.5, cameraHeight > 0.5, imageToBed != nil else { return false }
        // The corners must form a convex quadrilateral traversed clockwise on screen.
        for i in 0..<4 {
            let a = corners[i], b = corners[(i + 1) % 4], c = corners[(i + 2) % 4]
            if (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x) <= 0 { return false }
        }
        return true
    }

    /// Direction from the foot end to the head end in image space, used to rotate frames upright.
    public var headDirection: SIMD2<Float> {
        guard corners.count == 4 else { return [0, -1] }
        let d = (corners[0] + corners[1]) / 2 - (corners[2] + corners[3]) / 2
        return SIMD2<Float>(d.x * imageAspect, d.y)
    }
}

public struct Homography: Sendable {
    let m: [Double]

    public init?(from: [SIMD2<Float>], to: [SIMD2<Float>]) {
        guard from.count == 4, to.count == 4 else { return nil }
        var a = [[Double]]()
        for i in 0..<4 {
            let x = Double(from[i].x), y = Double(from[i].y), u = Double(to[i].x), v = Double(to[i].y)
            a.append([x, y, 1, 0, 0, 0, -u * x, -u * y, u])
            a.append([0, 0, 0, x, y, 1, -v * x, -v * y, v])
        }
        for column in 0..<8 {
            var pivot = column
            for row in column..<8 where abs(a[row][column]) > abs(a[pivot][column]) { pivot = row }
            if abs(a[pivot][column]) < 1e-9 { return nil }
            a.swapAt(column, pivot)
            for row in 0..<8 where row != column {
                let f = a[row][column] / a[column][column]
                for k in column..<9 { a[row][k] -= f * a[column][k] }
            }
        }
        m = (0..<8).map { a[$0][8] / a[$0][$0] } + [1]
    }

    public func apply(_ p: SIMD2<Float>) -> SIMD2<Float>? {
        let x = Double(p.x), y = Double(p.y)
        let w = m[6] * x + m[7] * y + m[8]
        if abs(w) < 1e-9 { return nil }
        return SIMD2<Float>(Float((m[0] * x + m[1] * y + m[2]) / w), Float((m[3] * x + m[4] * y + m[5]) / w))
    }
}

/// Segment lengths in metres. Defaults come from average anthropometric ratios.
public struct BodyProportions: Codable, Equatable, Sendable {
    public var shoulderWidth: Float
    public var hipWidth: Float
    public var torso: Float
    public var neck: Float
    public var thigh: Float
    public var shin: Float
    public var upperArm: Float
    public var forearm: Float

    public init(height h: Float) {
        shoulderWidth = 0.21 * h; hipWidth = 0.11 * h; torso = 0.29 * h; neck = 0.11 * h
        thigh = 0.245 * h; shin = 0.246 * h; upperArm = 0.17 * h; forearm = 0.15 * h
    }

    /// Updates the lengths from samples taken while lying flat. Implausible values are ignored.
    public mutating func fit(samples: [[JointName: SIMD3<Float>]]) {
        func median(_ a: JointName, _ b: JointName, _ current: Float) -> Float {
            let values = samples.compactMap { s -> Float? in
                guard let p = s[a], let q = s[b] else { return nil }
                return simd_distance(SIMD2(p.x, p.z), SIMD2(q.x, q.z))
            }.sorted()
            guard values.count >= 5 else { return current }
            let m = values[values.count / 2]
            return (m > current * 0.7 && m < current * 1.4) ? m : current
        }
        shoulderWidth = median(.leftShoulder, .rightShoulder, shoulderWidth)
        hipWidth = median(.leftHip, .rightHip, hipWidth)
        torso = median(.neck, .pelvis, torso)
        neck = median(.head, .neck, neck)
        thigh = (median(.leftHip, .leftKnee, thigh) + median(.rightHip, .rightKnee, thigh)) / 2
        shin = (median(.leftKnee, .leftAnkle, shin) + median(.rightKnee, .rightAnkle, shin)) / 2
        upperArm = (median(.leftShoulder, .leftElbow, upperArm) + median(.rightShoulder, .rightElbow, upperArm)) / 2
        forearm = (median(.leftElbow, .leftWrist, forearm) + median(.rightElbow, .rightWrist, forearm)) / 2
    }
}
