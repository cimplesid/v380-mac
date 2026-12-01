import AVFoundation
import SwiftUI
import V380

@main
struct OpenV380App: App {
    @StateObject private var model = AppModel(cameras: SettingsStore.loadCameras())
    @StateObject private var lock = AppLock()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Camera audio through the speaker (not the earpiece), and the microphone for Talk.
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default,
                                                         options: [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        Diag.log("OpenV380 iOS \(AppVersion.description) launched")
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .environmentObject(lock)
                .overlay {
                    if lock.isLocked {
                        LockScreen(lock: lock)
                    } else if scenePhase != .active && lock.isEnabled {
                        // Hide the cameras in the app switcher.
                        Color(.systemBackground).overlay(Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary))
                    }
                }
                // Streams run only while the app is in front and unlocked (like the Mac window being open).
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        lock.willBecomeActive()
                        if !lock.isLocked { model.windowOpened() }
                    case .background:
                        lock.didEnterBackground()
                        model.windowClosed()
                    default:
                        break
                    }
                }
                .onChange(of: lock.isLocked) { _, locked in
                    if locked { model.windowClosed() } else if scenePhase == .active { model.windowOpened() }
                }
        }
    }
}

struct RootView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var lock: AppLock
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            Group {
                if model.hasCameras {
                    LiveScreen(model: model)
                } else {
                    CameraForm(camera: nil, others: [], isFirstRun: true, onSave: { try model.save($0) }, onRemove: nil)
                        .navigationTitle("Add a Camera")
                }
            }
            .toolbar {
                if model.hasCameras {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showSettings = true } label: { Image(systemName: "gearshape") }
                            .accessibilityLabel("Settings")
                    }
                }
            }
        }
        .sheet(isPresented: $showSettings) { CameraSettingsList(model: model).environmentObject(lock) }
        .onAppear { if !lock.isLocked { model.windowOpened() } }
    }
}

/// Cameras: edit, add, reorder (drag), remove.
struct CameraSettingsList: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var lock: AppLock
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.cameras) { camera in
                        NavigationLink {
                            CameraFormScreen(model: model, camera: camera)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(camera.name)
                                Text(camera.config.addressLabel + (camera.isHiddenInGrid ? " · hidden from All" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onMove { model.moveCameras(fromOffsets: $0, toOffset: $1) }
                } footer: {
                    Text("Drag to reorder (Edit). The order is used for the camera chips and the All grid.")
                }
                Section {
                    NavigationLink {
                        CameraFormScreen(model: model, camera: nil)
                    } label: {
                        Label("Add Camera", systemImage: "plus")
                    }
                }
                Section {
                    NavigationLink { AppLockSettings(lock: lock) } label: {
                        LabeledContent { Text(lock.isEnabled ? "On" : "Off") } label: { Label("App Lock", systemImage: "lock") }
                    }
                }
                Section {
                    NavigationLink { LogView() } label: { Label("Connection Log", systemImage: "doc.text.magnifyingglass") }
                    LabeledContent("Version", value: AppVersion.description)
                }
            }
            .navigationTitle("Cameras")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
    }
}

/// The shared camera form, closing itself after Save or Remove.
struct CameraFormScreen: View {
    @ObservedObject var model: AppModel
    let camera: SavedCamera?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        CameraForm(camera: camera, others: model.cameras.filter { $0.id != camera?.id }, isFirstRun: false,
                   onSave: { try model.save($0); dismiss() },
                   onRemove: camera.map { cam in { try? model.remove(cam.id); dismiss() } })
            .navigationTitle(camera?.name ?? "New Camera")
            .navigationBarTitleDisplayMode(.inline)
    }
}
