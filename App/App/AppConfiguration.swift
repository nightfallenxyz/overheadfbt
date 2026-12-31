import Foundation
import OverheadCore
import SwiftData

enum OutputMode: String, Codable, CaseIterable, Identifiable {
    case standalone = "Standalone"
    case vrchat = "VRChat OSC"
    case slimevr = "SlimeVR"
    var id: String { rawValue }
}

enum Lens: String, Codable, CaseIterable, Identifiable {
    case ultraWide = "Back 0.5×"
    case wide = "Back 1×"
    case front = "Front"
    var id: String { rawValue }
}

struct AppConfiguration: Codable, Equatable {
    var mode: OutputMode = .standalone
    var lens: Lens = .ultraWide
    var use3D = true
    /// Optional so settings saved by earlier builds still load.
    var lowerBodyOnly: Bool?
    var standingMode: Bool?
    var remoteCamera: Bool?
    var remoteCode: String?
    var recordVideo = false
    var minCutoff: Float = 1.2
    var beta: Float = 0.8
    var minimumConfidence: Float = 0.2
    var calibration = BedCalibration()
    var vrchat = VRChatSettings()
    var slimevr = SlimeVRSettings()

    static func load() -> AppConfiguration {
        guard let data = UserDefaults.standard.data(forKey: "config"),
              let value = try? JSONDecoder().decode(AppConfiguration.self, from: data) else { return AppConfiguration() }
        return value
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: "config") }
    }
}

@Model
final class CalibrationProfile {
    var name: String
    var date: Date
    var data: Data

    init(name: String, calibration: BedCalibration) {
        self.name = name
        self.date = Date()
        self.data = (try? JSONEncoder().encode(calibration)) ?? Data()
    }

    var calibration: BedCalibration? { try? JSONDecoder().decode(BedCalibration.self, from: data) }
}
