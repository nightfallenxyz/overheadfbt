import OverheadCore
import SwiftUI

struct DiagnosticsView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        List {
            Section("Performance") {
                LabeledContent("Camera FPS", value: String(format: "%.1f", state.stats.cameraFPS))
                LabeledContent("Inference FPS", value: String(format: "%.1f", state.stats.inferenceFPS))
                LabeledContent("Processing latency", value: String(format: "%.0f ms", state.stats.latencyMS))
                LabeledContent("Vision 3D height hint", value: state.stats.use3D ? "In use" : "Not available")
                LabeledContent("Thermal", value: state.stats.thermal)
            }
            Section("Network") {
                LabeledContent("Mode", value: state.config.mode.rawValue)
                LabeledContent("SlimeVR", value: state.slime.state.rawValue)
                LabeledContent("VRChat", value: state.vrchat.running ? "Sending (unconfirmed)" : "Off")
            }
            Section("Joints") {
                ForEach(JointName.allCases, id: \.self) { name in
                    let joint = state.skeleton.joints[name]
                    HStack {
                        Text(name.rawValue)
                        Spacer()
                        if let joint, joint.isTracked {
                            Text(joint.isPredicted ? "predicted" : String(format: "%.0f%%", joint.confidence * 100))
                                .foregroundStyle(confidenceColor(joint.confidence))
                            if let p = joint.position3D {
                                Text(String(format: "%.2f %.2f %.2f", p.x, p.y, p.z)).font(.caption.monospacedDigit())
                            }
                        } else {
                            Text("missing").foregroundStyle(.red)
                        }
                    }
                }
            }
        }
        .navigationTitle("Diagnostics")
    }
}
