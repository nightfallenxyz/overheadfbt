import XCTest
import simd
@testable import OverheadCore

final class StabilizerTests: XCTestCase {
    private let body: [JointName: Observation2D] = [
        .neck: Observation2D([0.5, 0.2], 0.9), .pelvis: Observation2D([0.5, 0.45], 0.9),
        .leftHip: Observation2D([0.55, 0.45], 0.9), .leftKnee: Observation2D([0.55, 0.65], 0.9),
        .leftAnkle: Observation2D([0.55, 0.8], 0.9)
    ]

    func testImpossibleJointIsDropped() {
        var s = PoseStabilizer()
        _ = s.apply(body, aspect: 9.0 / 16.0, at: 0)
        var bad = body
        bad[.leftAnkle] = Observation2D([0.02, 0.02], 0.9)
        XCTAssertNil(s.apply(bad, aspect: 9.0 / 16.0, at: 0.03)[.leftAnkle])
    }

    func testPhantomNeckIsReplaced() {
        var s = PoseStabilizer()
        _ = s.apply(body, aspect: 9.0 / 16.0, at: 0)
        var bad = body
        bad[.neck] = Observation2D([0.05, 0.02], 0.2)
        XCTAssertEqual(s.apply(bad, aspect: 9.0 / 16.0, at: 0.03)[.neck]!.point.y, 0.2, accuracy: 0.001)
    }

    func testBriefJumpIsHeldButARealMoveIsFollowed() {
        var s = PoseStabilizer()
        _ = s.apply(body, aspect: 9.0 / 16.0, at: 0)
        var moved = body
        moved[.leftKnee] = Observation2D([0.8, 0.55], 0.9)
        XCTAssertEqual(s.apply(moved, aspect: 9.0 / 16.0, at: 0.03)[.leftKnee]!.point.x, 0.55, accuracy: 0.001)
        var last: Float = 0
        for i in 2..<20 { last = s.apply(moved, aspect: 9.0 / 16.0, at: Double(i) * 0.03)[.leftKnee]!.point.x }
        XCTAssertEqual(last, 0.8, accuracy: 0.01)
    }

    func testJitterIsReduced() {
        var s = PoseStabilizer()
        var values: [Float] = []
        for i in 0..<60 {
            var noisy = body
            noisy[.leftKnee] = Observation2D([0.55 + (i % 2 == 0 ? 0.01 : -0.01), 0.65], 0.9)
            values.append(s.apply(noisy, aspect: 9.0 / 16.0, at: Double(i) / 30)[.leftKnee]!.point.x)
        }
        let tail = values.suffix(20)
        XCTAssertLessThan(tail.max()! - tail.min()!, 0.008)
    }
}
