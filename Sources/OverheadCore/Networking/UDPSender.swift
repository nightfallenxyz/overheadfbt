import Foundation
import Network

/// A UDP socket to one host that is rebuilt after errors.
public final class UDPSender: @unchecked Sendable {
    private let queue = DispatchQueue(label: "udp")
    private var connection: NWConnection?
    private let host: String
    private let port: UInt16
    private let lock = NSLock()
    private var _sent = 0
    private var _lastError: String?
    private var failedAt: Date?

    public var sent: Int { lock.lock(); defer { lock.unlock() }; return _sent }
    public var lastError: String? { lock.lock(); defer { lock.unlock() }; return _lastError }

    public init(host: String, port: UInt16) { self.host = host; self.port = port }

    private func makeConnection() -> NWConnection? {
        guard !host.isEmpty, let p = NWEndpoint.Port(rawValue: port) else { return nil }
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .udp)
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self else { return }
            switch state {
            case .failed(let e), .waiting(let e):
                self.record(error: e.localizedDescription)
                c?.cancel()
                if self.connection === c { self.connection = nil; self.failedAt = Date() }
            default: break
            }
        }
        c.start(queue: queue)
        return c
    }

    private func record(error: String?) { lock.lock(); _lastError = error; lock.unlock() }

    public func send(_ data: Data) {
        queue.async { [self] in
            if connection == nil {
                if let failedAt, Date().timeIntervalSince(failedAt) < 1 { return }
                connection = makeConnection()
            }
            connection?.send(content: data, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                if let error {
                    self.record(error: error.localizedDescription)
                } else {
                    self.lock.lock(); self._sent += 1; self._lastError = nil; self.lock.unlock()
                }
            })
        }
    }

    public func close() {
        queue.async { [self] in connection?.cancel(); connection = nil }
    }
}
