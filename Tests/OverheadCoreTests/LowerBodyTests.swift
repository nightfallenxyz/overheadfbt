import XCTest
import simd
@testable import OverheadCore

/// A pinhole camera off to the side of the bed, looking at its middle.
private struct SideCamera {
    let position: SIMD3<Float> = [1.6, 1.5, 0.5]
    let fieldOfView: Float = 90

    func project(_ p: SIMD3<Float>) -> SIMD2<Float> {
        let forward = simd_normalize(-position)
        let right = simd_normalize(simd_cross(forward, [0, 1, 0]))
        let down = simd_cross(forward, right)
        let d = p - position
        let focal = 0.5 / tan(fieldOfView * .pi / 360)
        let z = simd_dot(d, forward)
        return [0.5 + focal * simd_dot(d, right) / z / (9.0 / 16.0), 0.5 + focal * simd_dot(d, down) / z]
    }

    var calibration: BedCalibration {
        var c = BedCalibration(corners: [[-0.7, 0, -1], [0.7, 0, -1], [0.7, 0, 1], [-0.7, 0, 1]].map { project($0) })
        c.fieldOfView = fieldOfView
        return c
    }
}

final class LowerBodyTests: XCTestCase {
    private let camera = SideCamera()

    private func run(_ body: [JointName: SIMD3<Float>]) -> Skeleton {
        var engine = TrackingEngine()
        engine.lowerBodyOnly = true
        engine.calibration = camera.calibration
        let obs = body.mapValues { Observation2D(camera.project($0), 0.9) }
        var s = Skeleton()
        for i in 0..<30 { s = engine.update(observations: obs, at: Double(i) / 30) }
        return s
    }

    /// Flat on the back, with leg lengths matching the default 1.7 m proportions.
    private var flat: [JointName: SIMD3<Float>] {
        let p = BodyProportions(height: 1.7)
        var body: [JointName: SIMD3<Float>] = [.neck: [0, 0.1, -0.5]]
        for (x, hip, knee, ankle) in [(Float(1), JointName.leftHip, JointName.leftKnee, JointName.leftAnkle),
                                      (-1, .rightHip, .rightKnee, .rightAnkle)] {
            let h = SIMD3<Float>(x * p.hipWidth / 2, 0.1, 0)
            let k = h + [0, -0.02, sqrt(p.thigh * p.thigh - 0.0004)]
            body[hip] = h
            body[knee] = k
            body[ankle] = k + [0, -0.03, sqrt(p.shin * p.shin - 0.0009)]
        }
        return body
    }

    func testCameraPositionRecoveredFromCorners() {
        XCTAssertLessThan(simd_distance(camera.calibration.cameraPosition, camera.position), 0.02)
    }

    func testFlatLegsFromTheSide() {
        let s = run(flat)
        for n in TrackingEngine.lowerBodyJoints where n != .pelvis {
            XCTAssertLessThan(simd_distance(s.point(n)!, flat[n]!), 0.08, "\(n)")
        }
        XCTAssertEqual(s.orientation, .supine)
        XCTAssertEqual(Set(s.trackers.map(\.point)), [.waist, .leftKnee, .rightKnee, .leftFoot, .rightFoot])
    }

    func testRaisedKneeFromTheSide() {
        let p = BodyProportions(height: 1.7)
        var body = flat
        let hip = body[.leftHip]!
        let knee = hip + [0, p.thigh * sin(1.0), p.thigh * cos(1.0)]
        let drop = knee.y - 0.05
        body[.leftKnee] = knee
        body[.leftAnkle] = knee + [0, -drop, sqrt(p.shin * p.shin - drop * drop)]
        let s = run(body)
        XCTAssertGreaterThan(s.point(.leftKnee)!.y, 0.3)
        XCTAssertLessThan(s.point(.leftAnkle)!.y, 0.2)
    }

    func testUpperBodyIsNeverSent() {
        var body = flat
        body[.leftElbow] = [0.3, 0.1, -0.3]
        body[.head] = [0, 0.12, -0.7]
        let s = run(body)
        XCTAssertNil(s.point(.leftElbow))
        XCTAssertNil(s.tracker(.head))
        XCTAssertNil(s.tracker(.chest))
    }
}
