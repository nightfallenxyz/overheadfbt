import XCTest
import simd
@testable import OverheadCore

/// A synthetic person lying flat on their back, head toward the top of the image.
/// Positions are bed coordinates (x, z); the person's right is -x.
let supinePose: [JointName: SIMD2<Float>] = [
    .head: [0, -0.72],
    .leftShoulder: [0.178, -0.52], .rightShoulder: [-0.178, -0.52],
    .leftElbow: [0.24, -0.24], .rightElbow: [-0.24, -0.24],
    .leftWrist: [0.27, 0.0], .rightWrist: [-0.27, 0.0],
    .leftHip: [0.094, -0.03], .rightHip: [-0.094, -0.03],
    .leftKnee: [0.1, 0.385], .rightKnee: [-0.1, 0.385],
    .leftAnkle: [0.1, 0.8], .rightAnkle: [-0.1, 0.8]
]

func observePose(_ pose: [JointName: SIMD2<Float>], _ c: BedCalibration) -> [JointName: Observation2D] {
    let toImage = c.bedToImage!
    return pose.mapValues { p in
        // Apply the same parallax the camera would see for a joint 0.1 m above the mattress.
        let seen = c.nadir + (p - c.nadir) * (c.cameraHeight / (c.cameraHeight - 0.1))
        return Observation2D(toImage.apply(seen)!, 0.9)
    }
}

func track(_ engine: inout TrackingEngine, _ pose: [JointName: SIMD2<Float>], frames: Int = 30, start: Double = 0) -> Skeleton {
    var s = Skeleton()
    for i in 0..<frames {
        s = engine.update(observations: observePose(pose, engine.calibration), at: start + Double(i) / 30)
    }
    return s
}

final class CoreTests: XCTestCase {
    func testHomographyRoundTrip() {
        let c = BedCalibration(corners: [[0.2, 0.1], [0.8, 0.12], [0.95, 0.9], [0.05, 0.88]])
        XCTAssertTrue(c.isValid)
        let image = c.bedToImage!.apply([0.3, -0.4])!
        XCTAssertLessThan(simd_distance(c.imageToBed!.apply(image)!, [0.3, -0.4]), 1e-3)
        XCTAssertFalse(BedCalibration(corners: [[0.8, 0.1], [0.2, 0.1], [0.2, 0.9], [0.8, 0.9]]).isValid)
    }

    func testSupineSkeletonAndRotations() {
        var engine = TrackingEngine()
        let s = track(&engine, supinePose)
        XCTAssertEqual(s.orientation, .supine)
        XCTAssertEqual(s.trackers.count, TrackerPoint.allCases.count)
        let waist = s.tracker(.waist)!.rotation
        // Chest faces the ceiling; the body's down axis points to the foot of the bed.
        XCTAssertGreaterThan(waist.act([0, 0, -1]).y, 0.95)
        XCTAssertGreaterThan(waist.act([0, -1, 0]).z, 0.95)
        // The person's right is -x.
        XCTAssertLessThan(waist.act([1, 0, 0]).x, -0.95)
        XCTAssertEqual(s.point(.leftAnkle)!.z, 0.8, accuracy: 0.05)
    }

    func testProneAndSides() {
        var engine = TrackingEngine()
        var prone = supinePose
        for (k, v) in prone { prone[k] = [-v.x, v.y] }
        XCTAssertEqual(track(&engine, prone, frames: 60).orientation, .prone)

        for (headX, expected) in [(Float(0.08), BodyOrientation.leftSide), (-0.08, .rightSide)] {
            engine = TrackingEngine()
            var side = supinePose
            side[.leftShoulder] = [0.02, -0.52]; side[.rightShoulder] = [-0.02, -0.52]
            side[.head] = [headX, -0.72]
            XCTAssertEqual(track(&engine, side, frames: 60).orientation, expected)
        }
    }

    func testBentKneesAreRaised() {
        var engine = TrackingEngine()
        var bent = supinePose
        bent[.leftKnee] = [0.1, 0.17]
        bent[.leftAnkle] = [0.1, 0.45]
        let s = track(&engine, bent)
        XCTAssertGreaterThan(s.point(.leftKnee)!.y, 0.3)
        XCTAssertLessThan(s.point(.leftAnkle)!.y, s.point(.leftKnee)!.y)
        XCTAssertLessThan(s.point(.rightKnee)!.y, 0.15)
    }

    func testArmsOverheadProducesFiniteRotations() {
        var engine = TrackingEngine()
        var up = supinePose
        up[.leftElbow] = [0.2, -0.8]; up[.leftWrist] = [0.2, -1.05]
        let s = track(&engine, up)
        let q = s.tracker(.leftElbow)!.rotation
        XCTAssertTrue(q.real.isFinite)
        XCTAssertLessThan(q.act([0, -1, 0]).z, -0.8)
    }

    func testOcclusionIsNotFabricated() {
        var engine = TrackingEngine()
        _ = track(&engine, supinePose)
        var hidden = supinePose
        hidden[.leftAnkle] = nil
        let brief = track(&engine, hidden, frames: 2, start: 1.0)
        XCTAssertTrue(brief.joints[.leftAnkle]!.isPredicted)
        let long = track(&engine, hidden, frames: 30, start: 1.1)
        XCTAssertFalse(long.joints[.leftAnkle]!.isTracked)
        XCTAssertNil(long.joints[.leftAnkle]!.position3D)
        XCTAssertNil(long.tracker(.leftFoot))
    }

    func testOutlierRejected() {
        var filter = SkeletonFilter()
        func joint(_ x: Float) -> Joint { Joint(name: .head, position3D: [x, 0, 0], confidence: 1) }
        _ = filter.apply(joint(0), at: 0)
        XCTAssertEqual(filter.apply(joint(1.5), at: 0.033).position3D!.x, 0, accuracy: 0.001)
    }

    func testOSCEncoding() {
        let m = OSCMessage("/tracking/trackers/1/position", [.float(1), .float(-2.5), .float(3)])
        XCTAssertEqual(m.data.count % 4, 0)
        XCTAssertEqual(OSCMessage(data: m.data), m)
    }

    func testUnityEulerRoundTrip() {
        for e in [SIMD3<Float>(10, 20, 30), [-60, 170, -100], [45, -90, 5]] {
            let r = e * (.pi / 180)
            let q = simd_quatf(angle: r.y, axis: [0, 1, 0]) * simd_quatf(angle: r.x, axis: [1, 0, 0])
                * simd_quatf(angle: r.z, axis: [0, 0, 1])
            XCTAssertLessThan(simd_distance(VRChatOSC.eulerDegrees(q), e), 0.05)
        }
    }

    func testVRChatMessages() {
        var engine = TrackingEngine()
        let s = track(&engine, supinePose)
        let messages = VRChatOSC.messages(skeleton: s, assignment: VRChatOSC.defaultAssignment, sendHeadReference: true)
        XCTAssertEqual(messages.count, 17)
        XCTAssertEqual(messages.first?.address, "/tracking/trackers/1/position")
    }

    func testHeadReferenceWithoutAHeadAndStandingPose() {
        var pose = VRChatOSC.standingPose(height: 1.7)
        XCTAssertGreaterThan(pose.tracker(.head)!.position.y, pose.tracker(.waist)!.position.y)
        pose.trackers.removeAll { $0.point == .head }
        XCTAssertEqual(VRChatOSC.headPosition(pose, height: 1.7)!.y, 0.93 * 1.7, accuracy: 0.05)
    }

    func testLegsAreTrackedWithoutANeck() {
        var engine = TrackingEngine()
        let legsOnly = supinePose.filter { TrackingEngine.lowerBodyJoints.contains($0.key) }
        let points = Set(track(&engine, legsOnly).trackers.map(\.point))
        XCTAssertTrue(points.isSuperset(of: [.waist, .leftKnee, .rightKnee, .leftFoot, .rightFoot]))
        XCTAssertFalse(points.contains(.chest))
    }

    /// Lying back from the standing calibration pose must not turn the body round.
    func testStandingPoseFacesTheSameWayAsTheLyingBody() {
        var engine = TrackingEngine()
        let lying = track(&engine, supinePose).tracker(.waist)!.rotation
        let standing = VRChatOSC.standingPose(height: 1.7).tracker(.waist)!.rotation
        XCTAssertGreaterThan(simd_dot(lying.act([1, 0, 0]), standing.act([1, 0, 0])), 0.95)
    }

    func testRecordingRoundTrip() throws {
        var engine = TrackingEngine()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("t.jsonl")
        let writer = try SessionWriter(url: url, header: RecordingHeader(calibration: engine.calibration))
        for i in 0..<5 {
            let s = engine.update(observations: observePose(supinePose, engine.calibration), at: Double(i))
            try writer.append(RecordedFrame(skeleton: s, cameraFPS: 30, inferenceFPS: 30, latencyMS: 10))
        }
        writer.close()
        let session = try Session(url: url)
        XCTAssertEqual(session.frames.count, 5)
        XCTAssertEqual(session.duration, 4)
        XCTAssertEqual(session.frameIndex(at: 2.5), 2)
    }
}
