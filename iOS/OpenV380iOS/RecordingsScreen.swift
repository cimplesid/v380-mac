import SwiftUI
import V380

/// A small icon button (the shared recordings components use it; the Mac defines its own).
struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.semibold)).frame(width: 36, height: 32)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .accessibilityLabel(help)
    }
}

/// SD-card recordings for one camera: video, transport, a day's timeline and its recordings.
struct RecordingsScreen: View {
    @ObservedObject var model: AppModel
    @ObservedObject var playback: PlaybackController
    @State private var zoom: CGFloat = 1

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC") // camera local time, kept as if UTC (as everywhere in the app)
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            CameraChips(model: model)
            video
            transport
            DayNavigator(playback: playback)
                .padding(.horizontal, 8).padding(.top, 6)
            DayTimeline(playback: playback)
                .frame(height: 34)
                .padding(.horizontal, 12).padding(.vertical, 6)
            SegmentList(playback: playback)
        }
        .background(Color.black)
        .preferredColorScheme(.dark)
        .navigationTitle(model.selectedCamera.map { "\($0.name) · Recordings" } ?? "Recordings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.setMode(.recordings) }
        .onDisappear { model.setMode(.live) }
    }

    private var video: some View {
        ZStack {
            Color.black
            VideoSurface(renderer: playback.renderer, onZoom: { zoom = $0 })
                .aspectRatio(16 / 9, contentMode: .fit)
            switch playback.state {
            case .loading(let message):
                VStack(spacing: 8) { ProgressView().tint(.white); Text(message).font(.callout) }.foregroundStyle(.white)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.white).multilineTextAlignment(.center).padding()
            case .idle where playback.current == nil:
                Text(playback.segments.isEmpty ? "No recording selected" : "Pick a recording below or tap the timeline")
                    .font(.callout).foregroundStyle(.white.opacity(0.7))
            default:
                EmptyView()
            }
            if zoom > 1.01 {
                VStack {
                    HStack {
                        Spacer()
                        Button { playback.renderer.view.resetZoom() } label: {
                            Label(String(format: "%.1f×", zoom), systemImage: "arrow.down.right.and.arrow.up.left")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent).controlSize(.mini)
                    }
                    Spacer()
                }
                .padding(8)
            }
        }
        .frame(maxHeight: 320)
    }

    private var transport: some View {
        HStack(spacing: 4) {
            IconButton(symbol: "gobackward.10", help: "Back 10 seconds") { playback.skip(-10) }
            IconButton(symbol: playback.state == .playing ? "pause.fill" : "play.fill", help: "Play or pause") {
                if playback.current == nil, let first = playback.segments.first { playback.play(first) }
                else { playback.togglePause() }
            }
            IconButton(symbol: "goforward.10", help: "Forward 10 seconds") { playback.skip(10) }
            Text(playback.current == nil ? "--:--:--" : Self.clock.string(from: Date(timeIntervalSince1970: TimeInterval(playback.position))))
                .font(.callout.monospacedDigit()).foregroundStyle(.white)
                .frame(minWidth: 72)
            Spacer()
            Menu {
                ForEach([1.0, 2, 4, 8, 16, 32], id: \.self) { s in
                    Button { playback.setSpeed(s) } label: {
                        if s == playback.speed { Label("\(Int(s))×", systemImage: "checkmark") } else { Text("\(Int(s))×") }
                    }
                }
            } label: {
                Text("\(Int(playback.speed))×").font(.callout.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.white.opacity(0.15), in: Capsule())
                    .foregroundStyle(.white)
            }
            IconButton(symbol: model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                       help: model.muted ? "Unmute" : "Mute") { model.setMuted(!model.muted) }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(Color(white: 0.1))
    }
}
