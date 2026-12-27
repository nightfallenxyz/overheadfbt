import XCTest
import simd
@testable import OverheadCore

/// Runs against a real SlimeVR Server with VMC input enabled (CI starts one).
final class LiveSlimeVRTests: XCTestCase {
    private var host: String? { ProcessInfo.processInfo.environment["SLIMEVR_HOST"] }

    private func pump(_ connection: SlimeVRConnection, _ skeleton: Skeleton, seconds: Double) async throws {
        for _ in 0..<Int(seconds * 30) {
            await connection.update(skeleton)
            try await Task.sleep(nanoseconds: 33_000_000)
        }
    }

    func testRegistrationAssignmentDataAndReconnect() async throws {
        guard let host else { throw XCTSkip("SLIMEVR_HOST not set") }
        var engine = TrackingEngine()
        var bent = supinePose
        bent[.leftKnee] = [0.1, 0.17]; bent[.leftAnkle] = [0.1, 0.45]
        let skeleton = track(&engine, bent)

        var settings = SlimeVRSettings()
        settings.host = host
        settings.enabled = Set(TrackerPoint.allCases)
        let connection = SlimeVRConnection()
        await connection.start(settings)
        try await pump(connection, skeleton, seconds: 8)

        let status = await connection.snapshot()
        XCTAssertEqual(status.state, .connected, status.error ?? "")
        for pose in skeleton.trackers {
            guard let t = status.trackers[pose.point] else { XCTFail("\(pose.point) not registered"); continue }
            XCTAssertTrue(t.isOK, "\(pose.point) status")
            XCTAssertEqual(t.bodyPart, settings.part(pose.point), "\(pose.point) assignment")
            XCTAssertEqual(t.customName, SlimeVRAdapter.customName(pose.point))
            XCTAssertLessThan(simd_distance(t.position!, pose.position), 0.02, "\(pose.point) position")
            // What the solver uses must equal our bone rotation (q and -q are the same rotation).
            let dot = abs(simd_dot(t.adjustedRotation!.vector, pose.rotation.vector))
            XCTAssertGreaterThan(dot, 0.999, "\(pose.point) rotation \(t.adjustedRotation!.vector) vs \(pose.rotation.vector)")
        }

        // Disconnect, then connect again: trackers must come back under the same names.
        await connection.stop()
        let stopped = await connection.snapshot()
        XCTAssertEqual(stopped.state, .stopped)
        try await Task.sleep(nanoseconds: 6_000_000_000)
        await connection.start(settings)
        try await pump(connection, skeleton, seconds: 5)
        let again = await connection.snapshot()
        XCTAssertEqual(again.state, .connected)
        XCTAssertEqual(again.receivingCount, skeleton.trackers.count)
        await connection.stop()
    }

    func testUnreachableServerIsNotReportedConnected() async throws {
        var settings = SlimeVRSettings()
        settings.host = "127.0.0.1"
        settings.apiPort = 1
        settings.vmcPort = 2
        let connection = SlimeVRConnection()
        await connection.start(settings)
        var engine = TrackingEngine()
        try await pump(connection, track(&engine, supinePose), seconds: 2)
        let status = await connection.snapshot()
        XCTAssertNotEqual(status.state, .connected)
        XCTAssertNotEqual(status.state, .serverReachable)
        await connection.stop()
    }
}
