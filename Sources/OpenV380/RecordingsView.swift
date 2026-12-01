import AppKit
import SwiftUI
import UniformTypeIdentifiers
import V380

struct RecordingsView: View {
    @ObservedObject var playback: PlaybackController
    @ObservedObject var model: AppModel
    var topInset: CGFloat = 0
    @State private var showList = false
    @State private var zoom: CGFloat = 1
    @State private var showBulkSheet = false

    var body: some View {
        ZStack {
            VideoSurface(renderer: playback.renderer, onZoom: { z in withAnimation(.easeOut(duration: 0.12)) { zoom = z } })
                .opacity(playback.state == .playing || playback.state == .paused ? 1 : 0.35)

            centerMessage

            VStack(spacing: 0) {
                HStack {
                    DayNavigator(playback: playback)
                    ZoomBadge(zoom: zoom) { playback.renderer.view.resetZoom() }
                    Spacer()
                }
                .padding(.top, 8 + topInset).padding(.leading, 10)

                HStack(alignment: .top, spacing: 0) {
                    if showList {
                        SegmentList(playback: playback)
                            .frame(width: 210)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    Spacer()
                }
                .padding(.top, 8)

                Spacer(minLength: 0)
                transportBar
            }

            if playback.exportState != .idle {
                ExportOverlay(playback: playback)
            }
            if playback.bulkState != .idle {
                BulkOverlay(playback: playback)
            }
        }
        .sheet(isPresented: $showBulkSheet) {
            BulkSheet(defaultDay: playback.day) { from, to, folder in
                playback.bulkDownload(fromDay: from, toDay: to, into: folder)
            }
        }
    }

    @ViewBuilder private var centerMessage: some View {
        switch (playback.listState, playback.state) {
        case (.loading(let text), _):
            StatusMessage(spinner: true, text: text)
        case (.failed(let text), _):
            VStack(spacing: 10) {
                StatusMessage(text: "Couldn't read the SD card.\n\(text)")
                Button("Try again") { playback.reloadList() }
            }
        case (_, .loading(let text)):
            StatusMessage(spinner: true, text: text)
        case (_, .failed(let text)):
            VStack(spacing: 10) {
                StatusMessage(text: "Playback stopped.\n\(text)")
                Button("Try again") { playback.togglePause() }
            }
        case (.idle, .idle) where playback.segments.isEmpty:
            StatusMessage(text: "No recordings on this day.")
        case (.idle, .idle):
            StatusMessage(text: "\(playback.segments.count) recordings. Click the timeline below to play.")
        case (_, .ended):
            StatusMessage(text: "End of recordings for this day.")
        default:
            EmptyView()
        }
    }

    private var transportBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                IconButton(symbol: "list.bullet", help: "Recording list") {
                    withAnimation(.easeOut(duration: 0.18)) { showList.toggle() }
                }
                IconButton(symbol: "gobackward.10", help: "Back 10 seconds") { playback.skip(-10) }
                    .disabled(playback.current == nil)
                Button(action: playback.togglePause) {
                    Image(systemName: playback.state == .playing ? "pause.fill" : "play.fill")
                        .font(.title3).frame(width: 26, height: 22)
                }
                .buttonStyle(.borderless).foregroundStyle(.white)
                .help("Play / pause (Space)")
                .disabled(playback.current == nil)
                IconButton(symbol: "goforward.10", help: "Forward 10 seconds") { playback.skip(10) }
                    .disabled(playback.current == nil)

                if let seg = playback.current {
                    Text(PlaybackController.timeString(playback.position))
                        .font(.body.monospacedDigit().weight(.semibold)).foregroundStyle(.white)
                    if let kind = seg.kind, kind != .normal {
                        Text(kind == .motion ? "Motion" : "Alarm")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(SegmentColor.of(seg).opacity(0.85), in: Capsule())
                            .foregroundStyle(.white)
                    }
                }
                Spacer()

                Menu {
                    Section("Save from here as .mp4") {
                        Button("Next 15 seconds") { startExport(15) }
                        Button("Next 30 seconds") { startExport(30) }
                        Button("Next 1 minute") { startExport(60) }
                        Button("Next 5 minutes") { startExport(300) }
                        Button("Custom length…") { promptCustomMinutes() }
                        Button("To end of this recording") { startExport(nil) }
                    }
                    Section {
                        Button("Bulk download a date range…") { showBulkSheet = true }
                    }
                } label: {
                    Image(systemName: "square.and.arrow.down").frame(width: 22, height: 18)
                }
                .menuStyle(.borderlessButton).fixedSize().foregroundStyle(.white)
                .help("Download a clip, or bulk-download a whole date range")
                .disabled(playback.current == nil && playback.segments.isEmpty)

                Menu {
                    ForEach([1.0, 2.0, 4.0, 8.0, 16.0, 32.0], id: \.self) { s in
                        Button("\(Int(s))×") { playback.setSpeed(s) }
                    }
                } label: {
                    Text("\(Int(playback.speed))×").font(.callout.monospacedDigit())
                }
                .menuStyle(.borderlessButton).fixedSize().foregroundStyle(.white)
                .help("Playback speed — 16× and 32× scan by keyframes; sound plays at 1× only")

                MuteButton(model: model)
            }
            DayTimeline(playback: playback)
                .frame(height: 30)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.black.opacity(0.6))
    }

    /// Opens a save dialog and exports `seconds` from the current position (nil = to the end of the recording).
    private func startExport(_ seconds: UInt32?) {
        guard let seg = playback.current else { return }
        let start = playback.position
        let duration = seconds ?? (seg.end > start ? seg.end - start : 0)
        guard duration > 0 else { return }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = playback.fileName(
            stamp: PlaybackController.timeString(start).replacingOccurrences(of: ":", with: "-"))
        if panel.runModal() == .OK, let url = panel.url {
            playback.exportClip(from: start, duration: duration, to: url)
        }
    }

    /// Asks for a number of minutes (decimals allowed, e.g. 2.5) and exports that much from here.
    private func promptCustomMinutes() {
        let alert = NSAlert()
        alert.messageText = "Download how many minutes?"
        alert.informativeText = "From the current position. Decimals are fine (e.g. 2.5)."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        field.stringValue = "1"
        alert.accessoryView = field
        alert.addButton(withTitle: "Download")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let minutes = Double(field.stringValue.replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespaces)) ?? 0
        let seconds = UInt32(max(0, (minutes * 60).rounded()))
        if seconds > 0 { startExport(seconds) }
    }
}

/// Date-range + folder chooser for a bulk download.
struct BulkSheet: View {
    let defaultDay: Date
    let onStart: (Date, Date, URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var from: Date
    @State private var to: Date

    init(defaultDay: Date, onStart: @escaping (Date, Date, URL) -> Void) {
        self.defaultDay = defaultDay
        self.onStart = onStart
        _from = State(initialValue: defaultDay)
        _to = State(initialValue: defaultDay)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Bulk download").font(.headline)
            Text("Saves every recording in the range as its own .mp4 into a folder you pick. This can take a while and use a lot of space.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            DatePicker("From", selection: $from, in: ...Date(), displayedComponents: .date)
            DatePicker("To", selection: $to, in: ...Date(), displayedComponents: .date)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Choose Folder & Download…") { chooseFolderAndStart() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 380)
    }

    private func chooseFolderAndStart() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Download Here"
        if panel.runModal() == .OK, let folder = panel.url {
            let lo = min(from, to), hi = max(from, to)
            onStart(lo, hi, folder)
            dismiss()
        }
    }
}

/// Progress / result of a bulk download.
struct BulkOverlay: View {
    @ObservedObject var playback: PlaybackController

    var body: some View {
        VStack(spacing: 12) {
            switch playback.bulkState {
            case .running(let done, let total, let label, let fileProgress):
                Text(total == 0 ? "Preparing…" : "Downloading \(done + 1) of \(total)")
                    .font(.headline).foregroundStyle(.white)
                if total > 0 {
                    ProgressView(value: Double(done) + fileProgress, total: Double(total))
                        .frame(width: 260).tint(.white)
                    Text("\(label) · \(Int(fileProgress * 100))%")
                        .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
                } else {
                    ProgressView().tint(.white)
                }
                Button("Stop") { playback.cancelBulk() }
            case .finished(let count, let folder):
                Label("Downloaded \(count) clip\(count == 1 ? "" : "s")", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).font(.headline)
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]); playback.dismissBulk() }
                    Button("Done") { playback.dismissBulk() }.keyboardShortcut(.defaultAction)
                }
            case .failed(let message):
                Label("Bulk download failed", systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.headline)
                Text(message).font(.caption).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center)
                Button("OK") { playback.dismissBulk() }.keyboardShortcut(.defaultAction)
            case .idle:
                EmptyView()
            }
        }
        .padding(22)
        .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.45))
    }
}

/// Progress / result of a clip download, shown over the recordings view.
struct ExportOverlay: View {
    @ObservedObject var playback: PlaybackController

    var body: some View {
        VStack(spacing: 12) {
            switch playback.exportState {
            case .running(let p):
                ProgressView(value: p).frame(width: 240).tint(.white)
                Text("Saving clip… \(Int(p * 100))%").font(.callout).foregroundStyle(.white)
                Button("Cancel") { playback.cancelExport() }
            case .done(let url):
                Label("Clip saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.headline)
                Text(url.lastPathComponent).font(.caption).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]); playback.dismissExport() }
                    Button("Done") { playback.dismissExport() }.keyboardShortcut(.defaultAction)
                }
            case .failed(let message):
                Label("Couldn't save the clip", systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.headline)
                Text(message).font(.caption).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center)
                Button("OK") { playback.dismissExport() }.keyboardShortcut(.defaultAction)
            case .idle:
                EmptyView()
            }
        }
        .padding(22)
        .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.45))
    }
}
