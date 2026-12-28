import OverheadCore
import SwiftUI

struct HomeView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { LiveTrackingView() } label: {
                        Label(state.tracking ? "Live tracking (running)" : "Start tracking", systemImage: "figure.walk.motion")
                            .font(.headline)
                    }
                    Picker("Output", selection: $state.config.mode) {
                        ForEach(OutputMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                Section {
                    NavigationLink { CameraSenderView() } label: { Label("Use this phone as the camera", systemImage: "video") }
                }
                Section {
                    NavigationLink { CalibrationView() } label: { Label("Calibration", systemImage: "bed.double") }
                    NavigationLink { VRChatView() } label: { Label("VRChat connection", systemImage: "network") }
                    NavigationLink { SlimeVRView() } label: { Label("SlimeVR connection", systemImage: "dot.radiowaves.left.and.right") }
                    NavigationLink { DiagnosticsView() } label: { Label("Diagnostics", systemImage: "waveform.path.ecg") }
                    NavigationLink { RecordingsView() } label: { Label("Recordings", systemImage: "record.circle") }
                    NavigationLink { SettingsView() } label: { Label("Settings", systemImage: "gearshape") }
                }
            }
            .navigationTitle("Overhead FBT")
        }
        .alert("Overhead FBT", isPresented: Binding(get: { state.message != nil }, set: { if !$0 { state.message = nil } })) {
            Button("OK") {}
        } message: {
            Text(state.message ?? "")
        }
    }
}
