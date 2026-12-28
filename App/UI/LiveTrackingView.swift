import OverheadCore
import SwiftUI

struct LiveTrackingView: View {
    @EnvironmentObject var state: AppState
    @State private var show3D = false

    var body: some View {
        VStack(spacing: 8) {
            Picker("Display", selection: $show3D) {
                Text("Camera").tag(false)
                Text("3D").tag(true)
            }
            .pickerStyle(.segmented)

            ZStack {
                if show3D {
                    Skeleton3DView(skeleton: state.skeleton,
                                   bedSize: CGSize(width: CGFloat(state.config.calibration.bedWidth),
                                                   height: CGFloat(state.config.calibration.bedLength)))
                } else {
                    Color.black
                    CameraPreview(session: state.camera.session)
                    SkeletonOverlay(skeleton: state.skeleton)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack {
                Text(state.skeleton.orientation.label).bold()
                Spacer()
                Text("\(shownJoints.filter { state.skeleton.joints[$0]?.isTracked == true }.count)/\(shownJoints.count) joints")
                Spacer()
                Text(String(format: "%.0f fps · %.0f ms", state.stats.inferenceFPS, state.stats.latencyMS))
            }
            .font(.footnote.monospacedDigit())

            if state.config.mode != .standalone {
                Text(outputSummary).font(.footnote).foregroundStyle(.secondary)
            }

            HStack {
                Button(state.tracking ? "Stop" : "Start") {
                    if state.tracking { state.stopTracking() } else { state.startTracking() }
                }
                .buttonStyle(.borderedProminent)
                .tint(state.tracking ? .red : .green)
                .controlSize(.large)
                Button(state.recording ? "Stop recording" : "Record") {
                    if state.recording { state.stopRecording() } else { state.startRecording() }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(!state.tracking)
            }
        }
        .padding(.horizontal)
        .navigationTitle("Live tracking")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var shownJoints: [JointName] {
        state.config.lowerBodyOnly == true ? TrackingEngine.lowerBodyJoints : JointName.allCases
    }

    private var outputSummary: String {
        switch state.config.mode {
        case .standalone: return ""
        case .vrchat:
            return state.vrchat.running ? "VRChat: sending \(state.vrchat.activeTrackers) trackers (unconfirmed)" : "VRChat: set the headset IP"
        case .slimevr:
            return "SlimeVR: \(state.slime.state.rawValue) · \(state.slime.receivingCount) trackers"
        }
    }
}
