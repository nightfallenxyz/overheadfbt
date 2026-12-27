import AVKit
import OverheadCore
import SwiftUI

struct RecordingsView: View {
    @State private var files: [URL] = []

    var body: some View {
        List {
            if files.isEmpty { Text("No recordings yet. Use Record on the live screen.") }
            ForEach(files, id: \.self) { url in
                NavigationLink(url.deletingPathExtension().lastPathComponent) { PlaybackView(url: url) }
                    .swipeActions {
                        Button("Delete", role: .destructive) {
                            try? FileManager.default.removeItem(at: url)
                            try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("mov"))
                            load()
                        }
                        ShareLink(item: url)
                    }
            }
        }
        .navigationTitle("Recordings")
        .onAppear(perform: load)
    }

    private func load() {
        let all = (try? FileManager.default.contentsOfDirectory(at: AppState.sessionsDirectory, includingPropertiesForKeys: nil)) ?? []
        files = all.filter { $0.pathExtension == "jsonl" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}

struct PlaybackView: View {
    let url: URL
    @State private var session: Session?
    @State private var time = 0.0
    @State private var playing = false
    private let timer = Timer.publish(every: 1.0 / 30, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack {
            if let session, !session.frames.isEmpty {
                let frame = session.frames[session.frameIndex(at: time)]
                Skeleton3DView(skeleton: frame.skeleton,
                               bedSize: CGSize(width: CGFloat(session.header.calibration.bedWidth),
                                               height: CGFloat(session.header.calibration.bedLength)))
                Text("\(frame.skeleton.orientation.label) · \(String(format: "%.1f / %.1f s · %.0f fps", time, session.duration, frame.inferenceFPS))")
                    .font(.footnote.monospacedDigit())
                Slider(value: $time, in: 0...max(session.duration, 0.1))
                Button(playing ? "Pause" : "Play") {
                    if !playing && time >= session.duration { time = 0 }
                    playing.toggle()
                }
                .buttonStyle(.borderedProminent)
                let video = url.deletingPathExtension().appendingPathExtension("mov")
                if FileManager.default.fileExists(atPath: video.path) {
                    NavigationLink("Watch raw video") { VideoPlayer(player: AVPlayer(url: video)) }
                }
            } else {
                Text("This recording is empty.")
            }
        }
        .padding()
        .navigationTitle("Playback")
        .onAppear { session = try? Session(url: url) }
        .onReceive(timer) { _ in
            guard playing, let session else { return }
            time = min(session.duration, time + 1.0 / 30)
            if time >= session.duration { playing = false }
        }
    }
}
