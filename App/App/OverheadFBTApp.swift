import SwiftData
import SwiftUI

@main
struct OverheadFBTApp: App {
    @StateObject private var state = AppState()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(state)
                .preferredColorScheme(.dark)
                .onChange(of: scenePhase) { _, phase in
                    // The camera cannot run in the background.
                    if phase == .background { state.stopTracking() }
                }
        }
        .modelContainer(for: CalibrationProfile.self)
    }
}
