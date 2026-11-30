import SwiftUI
import V380

/// Root of the camera window: a tab per camera (when there are several), then live view, the live grid,
/// or recordings, with the controls they share.
struct CameraView: View {
    @ObservedObject var model: AppModel
    var onPinChange: (Bool) -> Void
    var onSettings: () -> Void

    /// Room for the camera tabs above each view's own top controls.
    private var topInset: CGFloat { model.cameras.count > 1 ? 34 : 0 }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black
            content

            HStack(spacing: 8) {
                if model.cameras.count > 1 { CameraTabs(model: model) } else { Spacer() }
                Picker("", selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
                    Text("Live").tag(AppModel.Mode.live)
                    Text("Recordings").tag(AppModel.Mode.recordings)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 170)
            }
            .padding(.top, 8).padding(.horizontal, 10)
        }
        .background(KeyCatcher { key in
            switch key {
            case "m": model.setMuted(!model.muted); return true
            case "t" where model.mode == .live:
                if let live = model.selectedLive { live.setTalking(!live.isTalking) }
                return true
            case " " where model.mode == .recordings: model.playback.togglePause(); return true
            case "0" where model.cameras.count > 1: model.select(.grid); return true
            default:
                // 1–9 pick a camera by its tab position.
                guard model.cameras.count > 1, let n = Int(key), (1...min(9, model.cameras.count)).contains(n) else { return false }
                model.select(.camera(model.cameras[n - 1].id))
                return true
            }
        })
    }

    @ViewBuilder private var content: some View {
        switch (model.mode, model.selectedCamera) {
        case (.live, let camera?):
            LiveView(live: model.liveController(for: camera.id), model: model, camera: camera, topInset: topInset,
                     onPinChange: onPinChange, onSettings: onSettings)
                .id(camera.id) // zoom, light and PTZ state belong to one camera
        case (.live, nil):
            LiveGrid(model: model, topInset: topInset, onPinChange: onPinChange, onSettings: onSettings)
        case (.recordings, _):
            RecordingsView(playback: model.playback, model: model, topInset: topInset)
                .id(model.selectedCamera?.id)
        }
    }
}

/// "All" plus one tab per camera. Keys 0 (all) and 1–9 switch too.
struct CameraTabs: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                if model.mode == .live {
                    tab("All", symbol: "square.grid.2x2", selected: model.selection == .grid,
                        help: "Watch every camera at once (0)") { model.select(.grid) }
                }
                ForEach(Array(model.cameras.enumerated()), id: \.element.id) { index, camera in
                    tab(camera.name, symbol: nil, selected: model.selection == .camera(camera.id),
                        help: index < 9 ? "\(camera.name) (\(index + 1))" : camera.name) {
                        model.select(.camera(camera.id))
                    }
                }
            }
        }
        .frame(height: 24)
    }

    private func tab(_ title: String, symbol: String?, selected: Bool, help: String,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol) }
                Text(title).lineLimit(1)
            }
            .font(.callout.weight(selected ? .semibold : .regular))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .foregroundStyle(selected ? Color.black : Color.white)
            .background(selected ? Color.white : Color.black.opacity(0.55), in: Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct MuteButton: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Button { model.setMuted(!model.muted) } label: {
            Image(systemName: symbol).frame(width: 22, height: 18)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(model.audioUnavailable ? .white.opacity(0.4) : .white)
        .help(help)
    }

    private var symbol: String {
        if model.audioUnavailable { return "speaker.slash.fill" }
        return model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill"
    }

    private var help: String {
        if model.audioUnavailable { return "This camera isn't sending audio (its sound is off or encrypted)" }
        return model.muted ? "Unmute (M)" : "Mute (M)"
    }
}

/// Sends the Mac's microphone to the camera's speaker, like the talk button in V380 Pro.
struct TalkButton: View {
    @ObservedObject var live: LiveController

    var body: some View {
        Button { live.setTalking(!live.isTalking) } label: {
            Group {
                if live.talk == .connecting {
                    ProgressView().controlSize(.mini).tint(.white)
                } else {
                    Image(systemName: live.talk == .on ? "mic.fill" : "mic")
                }
            }
            .frame(width: 22, height: 18)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(live.talk == .on ? .red : .white)
        .disabled(live.state != .live)
        .help(live.isTalking ? "Stop talking (T)" : "Talk through the camera's speaker (T)")
    }
}

struct LiveView: View {
    @ObservedObject var live: LiveController
    @ObservedObject var model: AppModel
    let camera: SavedCamera
    var topInset: CGFloat = 0
    @AppStorage("pinned") private var pinned = true
    @State private var hovering = false

    var onPinChange: (Bool) -> Void
    var onSettings: () -> Void
    @State private var zoom: CGFloat = 1
    @State private var torchOn = false
    @State private var showPTZ = false
    @State private var talkNotice: String?

    var body: some View {
        ZStack {
            VideoSurface(renderer: live.renderer, onZoom: { z in withAnimation(.easeOut(duration: 0.12)) { zoom = z } })
                .opacity(live.state == .live ? 1 : 0.35)

            switch live.state {
            case .connecting(let message):
                StatusMessage(spinner: true, text: message)
            case .failed(let message):
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.yellow)
                    Text(message).foregroundStyle(.white).multilineTextAlignment(.center)
                    HStack {
                        Button("Settings…", action: onSettings)
                        Button("Try again") { model.reconnect() }
                    }
                }.padding()
            default:
                EmptyView()
            }

            VStack {
                HStack {
                    statusPill
                    ZoomBadge(zoom: zoom) { live.renderer.view.resetZoom() }
                    Spacer()
                }
                Spacer()
                if let talkNotice {
                    Text(talkNotice).font(.caption).foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.black.opacity(0.7), in: Capsule())
                        .transition(.opacity)
                }
                HStack(alignment: .bottom) {
                    if showPTZ, live.state == .live {
                        PTZPad { live.ptz($0) }.transition(.scale(scale: 0.8).combined(with: .opacity))
                    }
                    Spacer()
                }
                HStack(spacing: 8) {
                    if hovering { controls.transition(.opacity) }
                    Spacer()
                    HStack(spacing: 4) {
                        TalkButton(live: live)
                        MuteButton(model: model)
                    }
                    .padding(6)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 9))
                }
            }
            .padding(10)
            .padding(.top, topInset)
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .onChange(of: live.talk) { talk in
            let message: String?
            switch talk {
            case .on: message = "Talking — camera sound is paused"
            case .failed(let text): message = text
            default: message = nil
            }
            withAnimation(.easeOut(duration: 0.15)) { talkNotice = message }
        }
        .task(id: talkNotice) {
            // Errors fade on their own; the "Talking" notice stays until talk stops.
            guard talkNotice != nil, live.talk != .on else { return }
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { talkNotice = nil }
        }
    }

    private var statusPill: some View {
        HStack(spacing: 6) {
            Circle().fill(live.state == .live ? Color.red : Color.gray).frame(width: 8, height: 8)
            Text(live.state == .live ? "LIVE" : "OFFLINE").font(.caption.weight(.bold))
            if live.state == .live {
                Text("\(live.detail) · \(live.fps) fps").font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
                if let route = live.route { RouteBadge(route: route) }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(.black.opacity(0.55), in: Capsule())
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Picker("", selection: Binding(get: { camera.config.hd }, set: { model.setHD($0) })) {
                Text("HD").tag(true)
                Text("SD").tag(false)
            }
            .pickerStyle(.segmented).frame(width: 90).labelsHidden()
            .help("HD is sharper; SD loads faster on weak Wi-Fi")

            Button {
                torchOn.toggle(); live.setTorch(torchOn)
            } label: {
                Image(systemName: torchOn ? "lightbulb.fill" : "lightbulb")
                    .frame(width: 22, height: 18)
                    .foregroundStyle(torchOn ? .yellow : .white)
            }
            .buttonStyle(.borderless)
            .help("Toggle the camera's light")
            .disabled(live.state != .live)

            Button {
                withAnimation(.easeOut(duration: 0.15)) { showPTZ.toggle() }
            } label: {
                Image(systemName: "dpad").frame(width: 22, height: 18)
                    .foregroundStyle(showPTZ ? .yellow : .white)
            }
            .buttonStyle(.borderless)
            .help("Move the camera (pan/tilt)")
            .disabled(live.state != .live)

            IconButton(symbol: pinned ? "pin.fill" : "pin", help: "Keep window on top") {
                pinned.toggle(); onPinChange(pinned)
            }
            IconButton(symbol: "arrow.clockwise", help: "Reconnect") { model.reconnect() }
            IconButton(symbol: "gearshape", help: "Settings", action: onSettings)
        }
        .padding(6)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 9))
    }
}

/// Directional pad for pan/tilt. Press and hold an arrow to move; release to stop.
struct PTZPad: View {
    let onMove: (PTZDirection?) -> Void

    var body: some View {
        VStack(spacing: 4) {
            arrow(.up, "chevron.up")
            HStack(spacing: 4) {
                arrow(.left, "chevron.left")
                Image(systemName: "video.fill").font(.caption)
                    .frame(width: 40, height: 40).foregroundStyle(.white.opacity(0.4))
                arrow(.right, "chevron.right")
            }
            arrow(.down, "chevron.down")
        }
        .padding(8)
        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    private func arrow(_ direction: PTZDirection, _ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.body.weight(.bold))
            .frame(width: 40, height: 40)
            .background(.white.opacity(0.15), in: Circle())
            .foregroundStyle(.white)
            .contentShape(Circle())
            // pressing==true on press-down, false on release — hold to move, release to stop.
            .onLongPressGesture(minimumDuration: 0.01, maximumDistance: 60,
                                pressing: { onMove($0 ? direction : nil) }, perform: {})
    }
}

/// Small "2.0×" pill with a reset button, shown while the video is zoomed in.
struct ZoomBadge: View {
    let zoom: CGFloat
    let onReset: () -> Void

    var body: some View {
        if zoom > 1.01 {
            Button(action: onReset) {
                HStack(spacing: 4) {
                    Text(String(format: "%.1f×", zoom)).font(.caption.monospacedDigit().weight(.semibold))
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.caption2)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(.black.opacity(0.55), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Reset zoom (or double-click the video)")
            .transition(.opacity)
        }
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 22, height: 18)
        }
        .buttonStyle(.borderless).foregroundStyle(.white).help(help)
    }
}

struct StatusMessage: View {
    var spinner = false
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            if spinner { ProgressView().controlSize(.large).tint(.white) }
            Text(text).font(.callout).foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.center).padding(.horizontal)
        }
    }
}

/// Window-level key shortcuts without stealing focus from text fields.
struct KeyCatcher: NSViewRepresentable {
    let handler: (String) -> Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === view.window, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  !(event.window?.firstResponder is NSTextView),
                  let chars = event.charactersIgnoringModifiers?.lowercased() else { return event }
            return handler(chars) ? nil : event
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var monitor: Any?
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

/// Shows whether a camera is reached on the local network (red) or over the internet (green).
struct RouteBadge: View {
    let route: ConnectionRoute

    var body: some View {
        Label(route == .local ? "LOCAL" : "REMOTE", systemImage: route == .local ? "wifi" : "globe")
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(route == .local ? Color.red : Color.green, in: Capsule())
            .help(route == .local ? "Connected directly on your local network" : "Connected over the internet")
    }
}
