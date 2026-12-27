import Foundation
import Network

/// Finds SlimeVR servers by trying the API port on every address of the local /24 network.
public enum NetworkDiscovery {
    public static func localIPv4() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var pointer = list
        while let p = pointer {
            let i = p.pointee
            if let address = i.ifa_addr, address.pointee.sa_family == UInt8(AF_INET), String(cString: i.ifa_name) == "en0" {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                return String(cString: host)
            }
            pointer = i.ifa_next
        }
        return nil
    }

    private static func probe(_ host: String, port: UInt16) async -> Bool {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "probe")
            let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            var done = false
            func finish(_ value: Bool) {
                if done { return }
                done = true
                c.cancel()
                continuation.resume(returning: value)
            }
            c.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                default: break
                }
            }
            c.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 1.2) { finish(false) }
        }
    }

    public static func findServers(port: UInt16 = 21110) async -> [String] {
        guard let own = localIPv4() else { return [] }
        let prefix = own.split(separator: ".").prefix(3).joined(separator: ".")
        return await withTaskGroup(of: String?.self) { group in
            for i in 1...254 {
                let host = "\(prefix).\(i)"
                group.addTask { await probe(host, port: port) ? host : nil }
            }
            var found: [String] = []
            for await r in group { if let r { found.append(r) } }
            return found.sorted()
        }
    }
}
