import OverheadCore
import SwiftUI

struct SlimeVRView: View {
    @EnvironmentObject var state: AppState
    @State private var found: [String] = []
    @State private var searching = false

    var body: some View {
        Form {
            Section("Server") {
                Toggle("Enable SlimeVR", isOn: Binding(
                    get: { state.config.mode == .slimevr },
                    set: { state.config.mode = $0 ? .slimevr : .standalone }))
                HostField(title: "Server IP (the PC running SlimeVR)", text: $state.config.slimevr.host)
                PortField(title: "VMC input port", value: $state.config.slimevr.vmcPort)
                PortField(title: "API port", value: $state.config.slimevr.apiPort)
                Button(searching ? "Searching…" : "Find servers on this Wi-Fi") {
                    searching = true
                    Task {
                        found = await NetworkDiscovery.findServers(port: state.config.slimevr.apiPort)
                        searching = false
                        if found.isEmpty { state.message = "No SlimeVR server found. Enter its IP address." }
                    }
                }
                .disabled(searching)
                ForEach(found, id: \.self) { ip in
                    Button("Use \(ip)") {
                        state.config.slimevr.host = ip
                        state.config.mode = .slimevr
                    }
                }
                Button("Reconnect") { state.reconnect() }
            }
            Section("Connection") {
                LabeledContent("Status", value: state.slime.state.rawValue)
                LabeledContent("Trackers confirmed", value: "\(state.slime.receivingCount)")
                LabeledContent("Packets per second", value: String(format: "%.0f", state.slime.packetRate))
                LabeledContent("Last server reply", value: state.slime.lastResponse.map { $0.formatted(date: .omitted, time: .standard) } ?? "Never")
                if let e = state.slime.error { Text(e).font(.footnote).foregroundStyle(.red) }
                if state.slime.state == .serverReachable {
                    Text("Start tracking. If trackers still don't appear, enable VMC in SlimeVR (Settings → OSC → VMC, port in 39540) and allow UDP through the PC firewall.")
                        .font(.footnote)
                }
                Stepper("Send rate: \(Int(state.config.slimevr.rate)) Hz", value: $state.config.slimevr.rate, in: 10...60, step: 5)
            }
            Section("Virtual trackers") {
                Toggle("Assign body parts automatically", isOn: $state.config.slimevr.autoAssign)
                ForEach(TrackerPoint.allCases) { point in
                    VStack(alignment: .leading) {
                        Toggle(isOn: Binding(
                            get: { state.config.slimevr.enabled.contains(point) },
                            set: { on in
                                if on { state.config.slimevr.enabled.insert(point) }
                                else { state.config.slimevr.enabled.remove(point) }
                            })) {
                            HStack {
                                Text(point.label)
                                Spacer()
                                Text(status(point)).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        Picker("Body part", selection: Binding(
                            get: { state.config.slimevr.part(point) },
                            set: { state.config.slimevr.assignment[point] = $0 })) {
                            ForEach(SlimeBodyPart.allCases.filter { $0 != .none }, id: \.self) { Text($0.label).tag($0) }
                        }
                        .font(.footnote)
                    }
                }
                Button("Apply these assignments to the server") { state.applySlimeAssignments() }
            }
            Section("Important") {
                Text("Do not press Full Reset, Yaw Reset or Mounting Reset in SlimeVR for these trackers: resets assume you are standing and will twist a lying pose. In SlimeVR, also turn off skating correction and floor clip. If you use a headset as SlimeVR's head, turn the Head tracker off here.")
                    .font(.footnote)
            }
        }
        .navigationTitle("SlimeVR")
    }

    private func status(_ point: TrackerPoint) -> String {
        if !state.config.slimevr.enabled.contains(point) { return "Disabled" }
        guard state.config.mode == .slimevr, let t = state.slime.trackers[point] else { return "Not registered" }
        return (t.isOK ? "Tracking" : "Timed out") + (t.bodyPart == .none ? " · unassigned" : " · \(t.bodyPart.label)")
    }
}
