import Foundation

public struct RecordingHeader: Codable, Sendable {
    public var created: Date
    public var calibration: BedCalibration
    public init(created: Date = Date(), calibration: BedCalibration) { self.created = created; self.calibration = calibration }
}

public struct RecordedFrame: Codable, Sendable {
    public var skeleton: Skeleton
    public var cameraFPS: Double
    public var inferenceFPS: Double
    public var latencyMS: Double
    public init(skeleton: Skeleton, cameraFPS: Double, inferenceFPS: Double, latencyMS: Double) {
        self.skeleton = skeleton; self.cameraFPS = cameraFPS; self.inferenceFPS = inferenceFPS; self.latencyMS = latencyMS
    }
}

/// JSON Lines: a header line followed by one frame per line.
public final class SessionWriter {
    private let handle: FileHandle
    private let encoder = JSONEncoder()

    public init(url: URL, header: RecordingHeader) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
        try write(header)
    }

    private func write<T: Encodable>(_ value: T) throws {
        var data = try encoder.encode(value)
        data.append(10)
        try handle.write(contentsOf: data)
    }

    public func append(_ frame: RecordedFrame) throws { try write(frame) }
    public func close() { try? handle.close() }
}

public struct Session: Sendable {
    public var header: RecordingHeader
    public var frames: [RecordedFrame]

    public init(url: URL) throws {
        let lines = try Data(contentsOf: url).split(separator: 10)
        let decoder = JSONDecoder()
        guard let first = lines.first else { throw CocoaError(.fileReadCorruptFile) }
        header = try decoder.decode(RecordingHeader.self, from: Data(first))
        frames = lines.dropFirst().compactMap { try? decoder.decode(RecordedFrame.self, from: Data($0)) }
    }

    public var duration: TimeInterval {
        guard let a = frames.first, let b = frames.last else { return 0 }
        return b.skeleton.timestamp - a.skeleton.timestamp
    }

    public func frameIndex(at offset: TimeInterval) -> Int {
        guard let start = frames.first?.skeleton.timestamp else { return 0 }
        return frames.lastIndex { $0.skeleton.timestamp - start <= offset } ?? 0
    }
}
