import OverheadCore
import SwiftData
import SwiftUI

struct CalibrationView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.modelContext) private var context
    @Query(sort: \CalibrationProfile.date, order: .reverse) private var profiles: [CalibrationProfile]
    @State private var profileName = ""

    private let cornerNames = ["Head L", "Head R", "Foot R", "Foot L"]

    var body: some View {
        Form {
            Section("1. Bed corners") {
                Text("Mount the phone above the bed looking straight down (any angle works in lower-body mode), then drag each marker onto its mattress corner. “Head” is the pillow end; left and right are as seen with the pillow at the top. A corner outside the picture can be dragged into the black margin.")
                    .font(.footnote)
                cornerEditor.frame(height: 480)
                HStack {
                    Button(state.tracking ? "Stop camera" : "Start camera") {
                        if state.tracking { state.stopTracking() } else { state.startTracking() }
                    }
                    Spacer()
                    Button("Reset corners") { state.config.calibration.corners = BedCalibration.defaultCorners }
                }
                .buttonStyle(.borderless)
                if !state.config.calibration.isValid {
                    Text("The corners cross each other or are out of order.").foregroundStyle(.red)
                }
            }
            Section("2. Measurements (metres)") {
                measure("Bed width", \.bedWidth, 0.7...2.2)
                measure("Bed length", \.bedLength, 1.6...2.4)
                measure("Camera above mattress", \.cameraHeight, 0.8...3.0)
                measure("Mattress above floor", \.mattressHeight, 0.0...1.2)
                measure("Your height", \.userHeight, 1.2...2.2)
            }
            Section("3. Body and origin") {
                if let text = state.countdown { Text(text).font(.title2.bold()) }
                Button("Capture body proportions (10 s delay)") { state.captureProportions() }
                if state.config.calibration.proportions != nil {
                    Button("Use average proportions", role: .destructive) { state.config.calibration.proportions = nil }
                }
                Button("Set VR origin under my hips (8 s delay)") { state.setOriginUnderHips() }
                VStack(alignment: .leading) {
                    Text("Rotate VR space: \(Int(state.config.calibration.yawDegrees))°")
                    Slider(value: $state.config.calibration.yawDegrees, in: -180...180, step: 5)
                }
            }
            Section("4. Orientation check") {
                Text("Detected: \(state.skeleton.orientation.label)")
                Picker("Orientation", selection: $state.orientationOverride) {
                    Text("Automatic").tag(BodyOrientation?.none)
                    ForEach(BodyOrientation.allCases.filter { $0 != .unknown }, id: \.self) {
                        Text($0.label).tag(BodyOrientation?.some($0))
                    }
                }
            }
            Section("Profiles") {
                HStack {
                    TextField("Profile name", text: $profileName)
                    Button("Save") {
                        context.insert(CalibrationProfile(name: profileName, calibration: state.config.calibration))
                        try? context.save()
                        profileName = ""
                    }
                    .disabled(profileName.isEmpty || !state.config.calibration.isValid)
                }
                ForEach(profiles) { profile in
                    Button(profile.name) {
                        if let c = profile.calibration {
                            state.config.calibration = c
                            state.message = "Loaded “\(profile.name)”."
                        }
                    }
                }
                .onDelete { $0.map { profiles[$0] }.forEach(context.delete) }
            }
        }
        .navigationTitle("Calibration")
    }

    private func measure(_ label: String, _ key: WritableKeyPath<BedCalibration, Float>, _ range: ClosedRange<Float>) -> some View {
        Stepper(value: Binding(get: { state.config.calibration[keyPath: key] },
                               set: { state.config.calibration[keyPath: key] = $0 }),
                in: range, step: 0.05) {
            HStack {
                Text(label)
                Spacer()
                Text(String(format: "%.2f", state.config.calibration[keyPath: key])).monospacedDigit()
            }
        }
    }

    private var cornerEditor: some View {
        GeometryReader { geometry in
            let full = fittedRect(aspect: 9.0 / 16.0, in: geometry.size)
            // The picture is shown smaller, leaving room for corners that are out of frame.
            let rect = full.insetBy(dx: full.width * 0.15, dy: full.height * 0.15)
            ZStack {
                Color.black
                Group {
                    CameraPreview(session: state.camera.session)
                    SkeletonOverlay(skeleton: state.skeleton)
                }
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                Path { p in
                    let points = state.config.calibration.corners.map { screenPoint($0, in: rect) }
                    p.addLines(points)
                    p.closeSubpath()
                }
                .stroke(state.config.calibration.isValid ? Color.cyan : Color.red, lineWidth: 2)
                ForEach(0..<4, id: \.self) { i in
                    Text(cornerNames[i])
                        .font(.caption2.bold())
                        .padding(8)
                        .background(Circle().fill(Color.cyan.opacity(0.6)).frame(width: 48, height: 48))
                        .position(screenPoint(state.config.calibration.corners[i], in: rect))
                        .gesture(DragGesture(coordinateSpace: .named("corners")).onChanged { value in
                            let x = (value.location.x - rect.minX) / rect.width
                            let y = (value.location.y - rect.minY) / rect.height
                            state.config.calibration.corners[i] = [Float(min(max(x, -0.2), 1.2)), Float(min(max(y, -0.2), 1.2))]
                        })
                }
            }
            .coordinateSpace(name: "corners")
        }
    }
}
