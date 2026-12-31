import OverheadCore
import SwiftUI

struct VRChatView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Form {
            Section {
                Toggle("Send to VRChat", isOn: Binding(
                    get: { state.config.mode == .vrchat },
                    set: { state.config.mode = $0 ? .vrchat : .standalone }))
                HostField(title: "Headset or PC IP", text: $state.config.vrchat.host)
                PortField(title: "Port", value: $state.config.vrchat.port)
                Stepper("Rate: \(Int(state.config.vrchat.rate)) Hz", value: $state.config.vrchat.rate, in: 10...60, step: 5)
                Toggle("Align trackers to my head", isOn: Binding(
                    get: { state.config.vrchat.alignToHead != false },
                    set: { state.config.vrchat.alignToHead = $0 }))
            }
            Section("Calibrate in VRChat") {
                Button(state.config.standingMode == true ? "Align to camera" : "Send standing pose for 30 s") { state.sendStandingPose() }
                    .disabled(state.config.mode != .vrchat || state.config.vrchat.host.isEmpty)
                Text(state.config.standingMode == true
                    ? "Start tracking, face the phone, press this, then press Calibrate FBT in VRChat."
                    : "Stand or sit upright facing the way your feet will point when you lie down, press this, then press Calibrate FBT in VRChat while the pose is being sent. Afterwards lie down with tracking running.")
                    .font(.footnote)
            }
            Section("Status") {
                LabeledContent("Sender", value: state.vrchat.running ? "Running" : "Off")
                LabeledContent("Packets sent", value: "\(state.vrchat.packetsSent)")
                LabeledContent("Trackers being sent", value: "\(state.vrchat.activeTrackers)")
                if let e = state.vrchat.error { Text(e).foregroundStyle(.red) }
                Button("Restart sender") { state.reconnect() }
                Text("OSC has no replies, so the app cannot know whether VRChat received anything. Check in VRChat: Action Menu → Options → OSC → OSC Debug.")
                    .font(.footnote)
            }
            Section("Tracker slots") {
                ForEach(1...8, id: \.self) { slot in
                    Picker("Tracker \(slot)", selection: Binding(
                        get: { state.config.vrchat.assignment[slot] },
                        set: { state.config.vrchat.assignment[slot] = $0 })) {
                        Text("Disabled").tag(TrackerPoint?.none)
                        ForEach(TrackerPoint.allCases) { Text($0.label).tag(TrackerPoint?.some($0)) }
                    }
                }
            }
            Section("Setup") {
                Text("1. Phone and headset on the same Wi-Fi.\n2. In VRChat, turn OSC on.\n3. Enter the headset's IP above and start tracking.\n4. In VRChat use Calibrate FBT. If trackers are offset, use Settings → Auto-center OSC Trackers.")
                    .font(.footnote)
            }
        }
        .navigationTitle("VRChat")
    }
}

struct HostField: View {
    let title: String
    @Binding var text: String
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            TextField(title, text: $draft)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focused)
                .onSubmit(commit)
            if draft != text { Button("Set", action: commit).buttonStyle(.borderless) }
        }
        .onAppear { draft = text }
        .onChange(of: text) { _, value in draft = value }
        .onChange(of: focused) { _, value in if !value { commit() } }
    }

    private func commit() {
        let value = draft.trimmingCharacters(in: .whitespaces)
        if value != text { text = value }
    }
}

struct PortField: View {
    let title: String
    @Binding var value: UInt16
    var body: some View {
        LabeledContent(title) {
            TextField(title, value: $value, format: .number.grouping(.never))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
        }
    }
}
