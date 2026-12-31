import XCTest
import simd
@testable import OverheadCore

final class StandingTests: XCTestCase {
    /// A level camera one metre up, two and a half metres in front of the user (at -z, looking +z).
    private func project(_ p: SIMD3<Float>) -> SIMD2<Float> {
        let focal: Float = 0.5 / tan(75 * .pi / 360)
        let depth = p.z + 2.5
        return [0.5 + focal * -p.x / depth / (9.0 / 16.0), 0.5 - focal * (p.y - 1) / depth]
    }

    private func body(back: Float = 0) -> [JointName: SIMD3<Float>] {
        var b: [JointName: SIMD3<Float>] = [.head: [0, 1.58, 0], .neck: [0, 1.39, 0]]
        for (x, s, e, h, k, a) in [(Float(-1), JointName.leftShoulder, JointName.leftElbow, JointName.leftHip, JointName.leftKnee, JointName.leftAnkle),
                                   (1, .rightShoulder, .rightElbow, .rightHip, .rightKnee, .rightAnkle)] {
            b[s] = [x * 0.19, 1.39, 0]; b[e] = [x * 0.22, 1.1, 0]
            b[h] = [x * 0.1, 0.9, 0]; b[k] = [x * 0.1, 0.48, 0]; b[a] = [x * 0.1, 0.08, 0]
        }
        return b.mapValues { $0 + [0, 0, back] }
    }

    private func run(_ engine: inout TrackingEngine, _ b: [JointName: SIMD3<Float>], from: Int = 0) -> Skeleton {
        var s = Skeleton()
        for i in from..<(from + 60) {
            s = engine.update(observations: b.mapValues { Observation2D(project($0), 0.9) }, at: Double(i) / 30)
        }
        return s
    }

    private func engine() -> TrackingEngine {
        var e = TrackingEngine()
        e.standingMode = true
        return e
    }

    func testUprightBodyStandsOnTheFloor() {
        var e = engine()
        let s = run(&e, body())
        XCTAssertEqual(s.tracker(.waist)!.position.y, 0.9, accuracy: 0.1)
        XCTAssertLessThan(s.tracker(.leftFoot)!.position.y, 0.15)
        XCTAssertLessThan(s.tracker(.leftFoot)!.position.x, s.tracker(.rightFoot)!.position.x)
        XCTAssertGreaterThan(s.tracker(.waist)!.rotation.act([1, 0, 0]).x, 0.95)
    }

    func testWalkingBackMovesAway() {
        var e = engine()
        let near = run(&e, body()).tracker(.waist)!.position.z
        let far = run(&e, body(back: 0.8), from: 60).tracker(.waist)!.position.z
        XCTAssertEqual(far - near, 0.8, accuracy: 0.2)
    }

    func testRaisedKneeComesForward() {
        var e = engine()
        _ = run(&e, body())
        var b = body()
        b[.leftKnee] = [-0.1, 0.8, -0.4]
        b[.leftAnkle] = [-0.1, 0.4, -0.4]
        let s = run(&e, b, from: 60)
        XCTAssertLessThan(s.point(.leftKnee)!.z, s.point(.leftHip)!.z - 0.2)
    }

    func testLostLegStaysWithTheHipsBriefly() {
        var e = engine()
        _ = run(&e, body())
        var b = body()
        b[.leftKnee] = nil; b[.leftAnkle] = nil
        let points = b.mapValues { Observation2D(project($0), 0.9) }
        XCTAssertNotNil(e.update(observations: points, at: 2.1).tracker(.leftFoot))
        var last = Skeleton()
        for i in 0..<90 { last = e.update(observations: points, at: 2.2 + Double(i) / 30) }
        XCTAssertNil(last.tracker(.leftFoot))
    }
}
