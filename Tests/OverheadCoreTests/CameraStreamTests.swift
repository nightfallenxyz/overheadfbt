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
        let client = CameraStreamClient()
        client.onFrame = { data, fov in
            XCTAssertEqual(data, payload)
            XCTAssertEqual(fov, 106)
            got.fulfill()
        }
        client.start(code: clientCode, endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port.value)!))
        let timer = DispatchSource.makeTimerSource()
        timer.schedule(deadline: .now(), repeating: 0.1)
        timer.setEventHandler { server.send(payload, fieldOfView: 106) }
        timer.resume()
        wait(for: [got], timeout: expectFrame ? 8 : 3)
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
