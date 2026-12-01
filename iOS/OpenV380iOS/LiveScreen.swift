import SwiftUI
import V380

/// Camera chips on top, then one camera's live view with controls, or the All grid.
struct LiveScreen: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            CameraChips(model: model)
            Group {
                switch model.selection {
                case .grid:
                    GridView(model: model)
                case .camera:
                    if let camera = model.selectedCamera {
                        SingleCameraView(model: model, live: model.liveController(for: camera.id), name: camera.name)
                            .id(camera.id)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black)
        .navigationTitle(model.selectedCamera?.name ?? "All Cameras")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink {
                    RecordingsScreen(model: model, playback: model.playback)
                } label: {
                    Label("Recordings", systemImage: "film.stack")
                }
            }
        }
    }
}

struct CameraChips: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if model.cameras.count > 1 && model.mode == .live {
                    chip("All", selected: model.selection == .grid) { model.select(.grid) }
                }
                ForEach(model.cameras) { camera in
                    chip(camera.name, selected: model.selection == .camera(camera.id)) { model.select(.camera(camera.id)) }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .background(Color(.systemBackground))
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(selected ? Color.accentColor : Color(.secondarySystemBackground), in: Capsule())
                .foregroundStyle(selected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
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
    }
}

struct SingleCameraView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var live: LiveController
    let name: String
    @State private var zoom: CGFloat = 1
    @State private var light = false
    @State private var showPTZ = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                VideoSurface(renderer: live.renderer, onZoom: { z in zoom = z })
                    .aspectRatio(live.videoSize.map { $0.width / max($0.height, 1) } ?? 16 / 9, contentMode: .fit)
                    .opacity(live.state == .live ? 1 : 0.35)
                status
                VStack {
                    HStack(spacing: 6) {
                        if live.state == .live {
                            Circle().fill(.red).frame(width: 8, height: 8)
                            Text("\(live.detail) · \(live.fps) fps").font(.caption.monospacedDigit())
                            if let route = live.route { RouteBadge(route: route) }
                        }
                        Spacer()
                        if zoom > 1.01 {
                            Button { live.renderer.view.resetZoom() } label: {
                                Label(String(format: "%.1f×", zoom), systemImage: "arrow.down.right.and.arrow.up.left")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent).controlSize(.mini)
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(8)
                    Spacer()
                    if showPTZ, live.state == .live { PTZPad { live.ptz($0) }.padding(.bottom, 12) }
                }
            }
            controls
        }
        .onAppear { live.renderer.view.resetZoom() }
    }

    @ViewBuilder private var status: some View {
        switch live.state {
        case .connecting(let message):
            VStack(spacing: 8) { ProgressView().tint(.white); Text(message).font(.callout) }
                .foregroundStyle(.white)
        case .failed(let message):
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.yellow)
                Text(message).multilineTextAlignment(.center).foregroundStyle(.white)
                Button("Try Again") { model.reconnect() }.buttonStyle(.borderedProminent)
            }
            .padding()
        default:
            EmptyView()
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            control(model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", model.muted ? "Unmute" : "Mute") {
                model.setMuted(!model.muted)
            }
            control(light ? "lightbulb.fill" : "lightbulb", "Light", on: light) {
                light.toggle(); live.setTorch(light)
            }
            control("dpad", "PTZ", on: showPTZ) { showPTZ.toggle() }
            TalkButton(live: live)
                .frame(maxWidth: .infinity)
            control(model.selectedCamera?.config.hd ?? true ? "4k.tv.fill" : "tv", "HD") {
                model.setHD(!(model.selectedCamera?.config.hd ?? true))
            }
        }
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
        .disabled(live.state != .live)
    }

    private func control(_ symbol: String, _ title: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.title3)
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity)
            .foregroundStyle(on ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

/// Hold to talk: the phone's microphone plays on the camera's speaker.
struct TalkButton: View {
    @ObservedObject var live: LiveController
    @State private var pressing = false

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: live.isTalking ? "mic.fill" : "mic").font(.title3)
            Text(live.isTalking ? "Talking" : "Hold to Talk").font(.caption2)
        }
        .foregroundStyle(live.isTalking ? Color.red : Color.primary)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in if !pressing { pressing = true; live.setTalking(true) } }
            .onEnded { _ in pressing = false; live.setTalking(false) })
    }
}

/// Press and hold an arrow to move the camera; release to stop.
struct PTZPad: View {
    let onMove: (PTZDirection?) -> Void

    var body: some View {
        VStack(spacing: 4) {
            arrow("chevron.up", .up)
            HStack(spacing: 44) { arrow("chevron.left", .left); arrow("chevron.right", .right) }
            arrow("chevron.down", .down)
        }
        .padding(10)
        .background(.black.opacity(0.45), in: Circle())
    }

    private func arrow(_ symbol: String, _ direction: PTZDirection) -> some View {
        Image(systemName: symbol).font(.title2.weight(.bold)).foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in onMove(direction) }
                .onEnded { _ in onMove(nil) })
    }
}

/// Every camera shown in the All grid; tap a tile to open it.
struct GridView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        GeometryReader { geo in
            let columns = geo.size.width > geo.size.height ? 2 : 1
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: columns), spacing: 2) {
                    ForEach(model.gridCameras) { camera in
                        GridTile(live: model.liveController(for: camera.id), name: camera.name)
                            .aspectRatio(16 / 9, contentMode: .fit)
                            .onTapGesture { model.select(.camera(camera.id)) }
                    }
                }
            }
        }
        .overlay {
            if model.gridCameras.isEmpty {
                Text("Every camera is hidden from this view").foregroundStyle(.white)
            }
        }
    }
}

struct GridTile: View {
    @ObservedObject var live: LiveController
    let name: String

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black
            VideoSurface(renderer: live.renderer)
                .opacity(live.state == .live ? 1 : 0.35)
                .allowsHitTesting(false)
            if case .connecting = live.state { ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity) }
            HStack(spacing: 6) {
                Circle().fill(live.state == .live ? Color.red : Color.gray).frame(width: 7, height: 7)
                Text(name).font(.caption.weight(.semibold)).lineLimit(1)
                if let route = live.route, live.state == .live { RouteBadge(route: route) }
            }
            .foregroundStyle(.white)
            .padding(6)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
        }
        .clipped()
        .onAppear { live.renderer.view.resetZoom() }
    }
}
