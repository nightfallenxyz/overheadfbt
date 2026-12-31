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
            Section("Camera phone") {
                Toggle("Use another phone as the camera", isOn: Binding(
                    get: { state.config.remoteCamera == true },
                    set: { state.config.remoteCamera = $0 }))
                if state.config.remoteCamera == true {
                    TextField("Pairing code", text: Binding(
                        get: { state.config.remoteCode ?? "" },
                        set: { state.config.remoteCode = $0 }))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    Text("On the other phone open “Use this phone as the camera”. Both must be on the same Wi-Fi. Recalibrate the bed corners after moving it.")
                        .font(.footnote)
                }
            }
            Section("Tracking") {
                Picker("Position", selection: Binding(
                    get: { state.config.standingMode == true },
                    set: { state.config.standingMode = $0 })) {
                    Text("In bed").tag(false)
                    Text("Standing").tag(true)
                }
                .pickerStyle(.segmented)
                if state.config.standingMode == true {
                    Text("Stand the phone upright about waist height, 2–3 m away, with your whole body in view. Face it. No bed calibration is needed; set your height under Calibration.")
                        .font(.footnote)
                }
                Toggle("Lower body only (angled camera)", isOn: Binding(
                    get: { state.config.lowerBodyOnly == true },
                    set: { state.config.lowerBodyOnly = $0 }))
                Text("Tracks hips, knees and feet. The phone can view the bed from the side or at a slant. Place the four bed corners accurately and enter the real bed size, because the camera position is worked out from them.")
                    .font(.footnote)
            }
            Section("Smoothing") {
                slider("Steadiness (lower = smoother)", $state.config.minCutoff, 0.3...4)
                slider("Responsiveness", $state.config.beta, 0...3)
                slider("Minimum joint confidence", $state.config.minimumConfidence, 0.05...0.7)
            }
            Section("Recording") {
                Toggle("Also record raw video", isOn: $state.config.recordVideo)
                Text("Recordings stay on this iPhone. Nothing is uploaded. Raw video is only recorded from this phone's own camera.").font(.footnote)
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
