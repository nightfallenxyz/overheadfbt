import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Form {
            Section("Camera") {
                Picker("Lens", selection: $state.config.lens) {
                    ForEach(Lens.allCases) { Text($0.rawValue).tag($0) }
                }
                Text("Recalibrate the bed corners after changing the lens.").font(.footnote)
                Toggle("Use Vision 3D as a height hint", isOn: $state.config.use3D)
            }
            Section("Smoothing") {
                slider("Steadiness (lower = smoother)", $state.config.minCutoff, 0.3...4)
                slider("Responsiveness", $state.config.beta, 0...3)
                slider("Minimum joint confidence", $state.config.minimumConfidence, 0.05...0.7)
            }
            Section("Recording") {
                Toggle("Also record raw video", isOn: $state.config.recordVideo)
                Text("Everything stays on this iPhone. Nothing is uploaded.").font(.footnote)
            }
        }
        .navigationTitle("Settings")
    }

    private func slider(_ label: String, _ value: Binding<Float>, _ range: ClosedRange<Float>) -> some View {
        VStack(alignment: .leading) {
            Text("\(label): \(String(format: "%.2f", value.wrappedValue))")
            Slider(value: value, in: range)
        }
    }
}
