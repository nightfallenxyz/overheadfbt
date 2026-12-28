import Network
import XCTest
@testable import OverheadCore

/// Real TLS connections over loopback.
final class CameraStreamTests: XCTestCase {
    private func exchange(serverCode: String, clientCode: String, expectFrame: Bool) throws {
        let server = CameraStreamServer()
        let ready = expectation(description: "listening")
        let port = Box()
        server.onReady = { port.value = $0; ready.fulfill() }
        try server.start(code: serverCode)
        wait(for: [ready], timeout: 5)

        let payload = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0) })
        let got = expectation(description: "frame")
        got.isInverted = !expectFrame
        got.assertForOverFulfill = false
        let asked = expectation(description: "settings")
        asked.isInverted = !expectFrame
        asked.assertForOverFulfill = false
        server.onSettings = { if $0 == DetectionSettings(lowerBody: true, orientation: 6) { asked.fulfill() } }
        let client = CameraStreamClient()
        client.update(DetectionSettings(lowerBody: true, orientation: 6))
        let pose = PoseFrame(observations: [.leftKnee: Observation2D([0.25, 0.5], 0.75)])
        client.onFrame = { data, fov, pose in
            XCTAssertEqual(pose?.observations[.leftKnee]?.confidence, 0.75)
            XCTAssertEqual(data, payload)
            XCTAssertEqual(fov, 106)
            got.fulfill()
        }
        client.start(code: clientCode, endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port.value)!))
        let timer = DispatchSource.makeTimerSource()
        timer.schedule(deadline: .now(), repeating: 0.1)
        timer.setEventHandler { server.send(payload, fieldOfView: 106, detection: pose) }
        timer.resume()
        wait(for: [got, asked], timeout: expectFrame ? 8 : 3)
        timer.cancel()
        client.stop()
        server.stop()
    }

    private final class Box: @unchecked Sendable { var value: UInt16 = 0 }

    func testFrameArrivesWithMatchingCode() throws {
        try exchange(serverCode: "ABCDE23456", clientCode: "abcde-23456", expectFrame: true)
    }

    func testWrongCodeSeesNothing() throws {
        try exchange(serverCode: "ABCDE23456", clientCode: "ZZZZZ99999", expectFrame: false)
    }
}
