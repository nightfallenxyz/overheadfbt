import Foundation

public enum OSCArgument: Equatable, Sendable {
    case float(Float)
    case int(Int32)
    case string(String)
}

public struct OSCMessage: Equatable, Sendable {
    public var address: String
    public var arguments: [OSCArgument]
    public init(_ address: String, _ arguments: [OSCArgument]) { self.address = address; self.arguments = arguments }

    private static func pad(_ s: String) -> Data {
        var d = Data(s.utf8)
        d.append(0)
        while d.count % 4 != 0 { d.append(0) }
        return d
    }

    public var data: Data {
        var out = Self.pad(address)
        var tags = ","
        var body = Data()
        for a in arguments {
            switch a {
            case .float(let f):
                tags += "f"
                withUnsafeBytes(of: f.bitPattern.bigEndian) { body.append(contentsOf: $0) }
            case .int(let i):
                tags += "i"
                withUnsafeBytes(of: i.bigEndian) { body.append(contentsOf: $0) }
            case .string(let s):
                tags += "s"
                body.append(Self.pad(s))
            }
        }
        out.append(Self.pad(tags))
        out.append(body)
        return out
    }

    public init?(data: Data) {
        let bytes = [UInt8](data)
        var i = 0
        func string() -> String? {
            guard i < bytes.count, let end = bytes[i...].firstIndex(of: 0) else { return nil }
            let s = String(decoding: bytes[i..<end], as: UTF8.self)
            i = (end + 4) / 4 * 4
            return s
        }
        func word() -> UInt32? {
            guard i + 4 <= bytes.count else { return nil }
            let v = bytes[i..<i + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            i += 4
            return v
        }
        guard let address = string(), address.hasPrefix("/"), let tags = string(), tags.hasPrefix(",") else { return nil }
        var args: [OSCArgument] = []
        for t in tags.dropFirst() {
            switch t {
            case "f": guard let v = word() else { return nil }; args.append(.float(Float(bitPattern: v)))
            case "i": guard let v = word() else { return nil }; args.append(.int(Int32(bitPattern: v)))
            case "s": guard let v = string() else { return nil }; args.append(.string(v))
            default: return nil
            }
        }
        self.init(address, args)
    }
}
