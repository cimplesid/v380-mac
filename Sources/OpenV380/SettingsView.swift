#if os(macOS)
import ServiceManagement
#else
import UIKit
#endif
import SwiftUI
import V380

#if os(macOS)
/// Settings window: the camera list (add, edit, remove) and general options. With no cameras yet,
/// it is just the form for the first one.
struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var pane: Pane?
    /// Called after a camera is saved (the window closes and shows it).
    var onSaved: () -> Void
    /// Called when the last camera is removed.
    var onAllRemoved: () -> Void

    enum Pane: Hashable {
        case camera(UUID)
        case new
    }

    init(model: AppModel, addingCamera: Bool, onSaved: @escaping () -> Void, onAllRemoved: @escaping () -> Void) {
        self.model = model
        self.onSaved = onSaved
        self.onAllRemoved = onAllRemoved
        let current = model.selectedCamera ?? model.cameras.first
        _pane = State(initialValue: addingCamera ? .new : current.map { .camera($0.id) } ?? .new)
    }

    var body: some View {
        if model.cameras.isEmpty {
            CameraForm(camera: nil, others: [], isFirstRun: true, onSave: save, onRemove: nil)
                .frame(width: 440, height: 470)
        } else {
            TabView {
                camerasPane.tabItem { Text("Cameras") }
                GeneralSettings().tabItem { Text("General") }
            }
            .padding(12)
            .frame(width: 660, height: 470)
        }
    }

    private var camerasPane: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $pane) {
                    ForEach(model.cameras) { camera in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(camera.name)
                            Text(camera.config.addressLabel + (camera.isHiddenInGrid ? " · hidden from All" : ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(Pane.camera(camera.id))
                    }
                    .onMove { model.moveCameras(fromOffsets: $0, toOffset: $1) } // drag to reorder
                    if pane == .new {
                        Text("New Camera").italic().tag(Pane.new)
                    }
                }
                Divider()
                HStack {
                    Button { pane = .new } label: {
                        Label("Add Camera", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                }
                .padding(8)
            }
            .frame(width: 190)

            Divider()

            switch pane {
            case .camera(let id):
                if let camera = model.cameras.first(where: { $0.id == id }) {
                    CameraForm(camera: camera, others: model.cameras.filter { $0.id != id }, isFirstRun: false,
                               onSave: save, onRemove: { remove(id) })
                        .id(id)
                }
            case .new:
                CameraForm(camera: nil, others: model.cameras, isFirstRun: false, onSave: save, onRemove: nil)
                    .id("new")
            case nil:
                Text("Select a camera").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func save(_ camera: SavedCamera) throws {
        try model.save(camera)
        pane = .camera(camera.id)
        onSaved()
    }

    private func remove(_ id: UUID) {
        do {
            try model.remove(id)
        } catch {
            Diag.log("settings: remove failed: \(error.localizedDescription)")
            return
        }
        if model.cameras.isEmpty {
            onAllRemoved()
        } else {
            pane = model.cameras.first.map { .camera($0.id) }
        }
    }
}

#endif

/// Name and login for one camera, with Test / Save / Remove.
struct CameraForm: View {
    let camera: SavedCamera?
    /// The other saved cameras, to catch adding the same device twice.
    let others: [SavedCamera]
    let isFirstRun: Bool
    var onSave: (SavedCamera) throws -> Void
    var onRemove: (() -> Void)?

    @State private var name: String
    @State private var kind: CameraKind
    @State private var deviceId: String
    @State private var host: String
    @State private var port: String
    @State private var username: String
    @State private var password: String
    @State private var remote: Bool
    @State private var showInGrid: Bool
    @State private var serial: String
    @State private var detecting = false
    @State private var detected: [DiscoveredCamera]?
    /// The camera turned out to have no password: the camera waiting for one to be set before saving.
    @State private var pendingCamera: SavedCamera?
    @State private var changingV380Password = false
    @State private var testResult: (ok: Bool, message: String)?
    @State private var testing = false
    @State private var confirmRemove = false

    init(camera: SavedCamera?, others: [SavedCamera], isFirstRun: Bool,
         onSave: @escaping (SavedCamera) throws -> Void, onRemove: (() -> Void)?) {
        self.camera = camera
        self.others = others
        self.isFirstRun = isFirstRun
        self.onSave = onSave
        self.onRemove = onRemove
        _name = State(initialValue: camera?.name ?? "")
        _kind = State(initialValue: camera?.config.kind ?? .v380)
        _deviceId = State(initialValue: camera.flatMap { $0.config.kind == .v380 ? String($0.config.deviceId) : nil } ?? "")
        _host = State(initialValue: camera?.config.host ?? "")
        _port = State(initialValue: camera.flatMap { $0.config.kind == .icsee ? String($0.config.port) : nil }
                      ?? String(CameraConfig.defaultICSeePort))
        _username = State(initialValue: camera?.config.username ?? "admin")
        _password = State(initialValue: camera?.config.password ?? "")
        // On for new cameras: Save reads the serial and, if the camera has no password, asks for one.
        _remote = State(initialValue: camera?.config.remote ?? true)
        _showInGrid = State(initialValue: !(camera?.isHiddenInGrid ?? false))
        _serial = State(initialValue: camera?.config.serial ?? "")
    }

    private var defaultName: String { "Camera \(others.count + 1)" }

    /// Builds a camera from the fields, or explains what is wrong.
    private func validated() -> Result<SavedCamera, ValidationError> {
        var config = camera?.config ?? CameraConfig(deviceId: 0, password: password,
                                                    hd: UserDefaults.standard.object(forKey: "hd") as? Bool ?? true)
        config.kind = kind
        switch kind {
        case .v380:
            // Tolerate pasted labels or spaces, e.g. "ID: 1234 5678".
            let digits = deviceId.filter(\.isNumber)
            guard !digits.isEmpty else { return .failure("Enter the Device ID (numbers only).") }
            guard let id = UInt32(digits) else {
                return .failure(ValidationError("That Device ID is too long (\(digits.count) digits). Please double-check it in V380 Pro."))
            }
            // Empty is allowed: a camera that never had a password is checked on Save (see prepareV380).
            config.deviceId = id
            config.host = ""
            config.port = 8800
        case .icsee:
            // Accept "192.168.1.20", "192.168.1.20:34567" or a pasted URL.
            var address = host.trimmingCharacters(in: .whitespacesAndNewlines)
            if let range = address.range(of: "://") { address = String(address[range.upperBound...]) }
            address = address.split(separator: "/").first.map(String.init) ?? ""
            var portText = port.trimmingCharacters(in: .whitespaces)
            if let colon = address.lastIndex(of: ":"), address.filter({ $0 == ":" }).count == 1 {
                portText = String(address[address.index(after: colon)...])
                address = String(address[..<colon])
            }
            let typedSerial = serial.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !address.isEmpty || (remote && !typedSerial.isEmpty) else {
                return .failure(remote ? "Enter the camera's IP address or its serial number." : "Enter the camera's IP address (or press Detect), or turn on Remote access to add it by serial number.")
            }
            guard let p = UInt16(portText.isEmpty ? String(CameraConfig.defaultICSeePort) : portText), p > 0 else {
                return .failure("The port must be a number (usually 34567).")
            }
            config.deviceId = 0
            config.host = address
            config.port = p
            config.remote = remote
            // Replaced by the camera's own answer on Save whenever it can be reached on this network.
            config.serial = typedSerial
        }
        // iCSee duplicates are checked after Save reads the serial (see `duplicate(of:)`).
        if kind == .v380, let duplicate = others.first(where: { $0.config.deviceKey == config.deviceKey }) {
            return .failure(ValidationError("That camera is already added as “\(duplicate.name)”."))
        }
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        config.username = user.isEmpty ? "admin" : user
        config.password = password
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return .success(SavedCamera(id: camera?.id ?? UUID(), name: trimmed.isEmpty ? camera?.name ?? defaultName : trimmed,
                                    config: config, hiddenInGrid: showInGrid ? nil : true))
    }

    struct ValidationError: Error, ExpressibleByStringLiteral {
        let message: String
        init(stringLiteral value: String) { message = value }
        init(_ value: String) { message = value }
    }

    var body: some View {
        Form {
            if isFirstRun {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Connect your camera").font(.headline)
                        Text("The details are stored in your Mac's Keychain. You can add more cameras later in Settings.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(camera == nil ? "Find cameras on this network" : "Detect cameras on this network")
                        Text("V380 and iCSee / XMEye cameras on the same Wi-Fi fill in automatically.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if detecting { ProgressView().controlSize(.small) }
                    Button { detect() } label: { Label("Detect Cameras", systemImage: "dot.radiowaves.left.and.right") }
                        .disabled(detecting)
                        .popover(isPresented: Binding(get: { detected != nil }, set: { if !$0 { detected = nil } }),
                                 arrowEdge: .bottom) {
                            DetectedList(cameras: detected ?? [], others: others, current: camera) { pick($0) }
                        }
                }
            }
            Section {
                Picker("Camera type", selection: $kind) {
                    Text("V380 / V380 Pro").tag(CameraKind.v380)
                    Text("iCSee / XMEye").tag(CameraKind.icsee)
                }
                .onChange(of: kind) { _ in testResult = nil }
                TextField("Name", text: $name, prompt: Text(camera?.name ?? defaultName))
                if kind == .v380 {
                    TextField("Device ID", text: $deviceId, prompt: Text("From the V380 Pro app"))
                } else {
                    TextField("IP address", text: $host, prompt: Text("e.g. 192.168.1.50"))
                    TextField("Port", text: $port, prompt: Text(String(CameraConfig.defaultICSeePort)))
                }
                Toggle("Show in the All view", isOn: $showInGrid)
                    .help("Turn off to leave this camera out of the All grid (e.g. while it's unplugged). It stays in the tabs.")
                TextField("Username", text: $username)
                PasswordField(title: "Device password", text: $password, prompt: kind == .icsee ? Text("Often empty") : nil)
                if kind == .icsee {
                    TextField("Serial number", text: $serial,
                              prompt: Text(remote ? "Read from the camera on Save, or type it" : "Optional"))
                        .help("The camera's cloud serial number (iCSee app → device info). Identifies the camera; needed for remote access.")
                    Toggle("Remote access (away from home)", isOn: $remote)
                        .onChange(of: remote) { _ in testResult = nil }
                }
            } footer: {
                Group {
                    if kind == .v380 {
                        Text("The Device ID is under the camera's name in V380 Pro. The password is the camera's own password, not your V380 account. OpenV380 connects through V380's cloud, so it works from anywhere. Saved in Keychain; only OpenV380 can read it without asking you.")
                    } else {
                        Text("Without Remote access, OpenV380 connects to iCSee cameras directly on your network. With it on, it connects through the iCSee cloud first (by the camera's serial number, read from the camera when you save) and falls back to your network if the cloud can't be reached. Remote video uses the SD stream and takes about 10 s to start. Find the IP address in iCSee → camera settings → network, or in your router; give the camera a fixed IP there. The username is usually “admin”; the password is the camera's own password, not your iCSee account. Saved in Keychain.")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                if testing { ProgressView().controlSize(.small) }
                if let r = testResult {
                    Label(r.message, systemImage: r.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(r.ok ? .green : .red).font(.callout)
                        .fixedSize(horizontal: false, vertical: true).lineLimit(3)
                }
                Spacer()
                if onRemove != nil {
                    Button("Remove Camera", role: .destructive) { confirmRemove = true }
                }
                if let camera, camera.config.kind == .v380, kind == .v380 {
                    Button("Change Password…") { changingV380Password = true }.disabled(testing)
                }
                Button("Test") { test() }.disabled(testing)
                Button(camera == nil ? "Add" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $changingV380Password) {
            SetPasswordSheet(required: true,
                             setPassword: { new, done in changeV380Password(new, done: done) },
                             skip: { changingV380Password = false },
                             cancel: { changingV380Password = false },
                             changeMode: true, maxLength: V380Session.maxPasswordLength)
        }
        .sheet(item: $pendingCamera) { camera in
            SetPasswordSheet(required: camera.config.kind == .icsee && camera.config.remote,
                             setPassword: { new, done in setPassword(new, on: camera, done: done) },
                             skip: { pendingCamera = nil; commit(camera) },
                             cancel: {
                                 pendingCamera = nil
                                 testResult = (false, "Remote access needs a camera password. Turn it off to save without one.")
                             },
                             v380: camera.config.kind == .v380,
                             maxLength: camera.config.kind == .v380 ? V380Session.maxPasswordLength : nil)
        }
        .confirmationDialog("Remove “\(camera?.name ?? "")”?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { onRemove?() }
        } message: {
            Text("Its login is deleted from this Mac. Recordings stay on the camera's SD card.")
        }
    }

    private func save() {
        Diag.log("settings: save tapped")
        switch validated() {
        case .failure(let e):
            Diag.log("settings: validation failed: \(e.message)")
            testResult = (false, e.message)
        case .success(let c):
            if c.config.kind == .icsee { prepareICSee(c) }
            else if c.config.password.isEmpty { prepareV380(c) }
            else { commit(c) }
        }
    }

    private func detect() {
        detecting = true; testResult = nil
        let saved = others + (camera.map { [$0] } ?? [])
        DispatchQueue.global().async {
            let found = CameraDiscovery.find().map { Self.withSerial($0, from: saved) }
            Diag.log("settings: detect found \(found.count) camera(s)")
            DispatchQueue.main.async { detecting = false; detected = found }
        }
    }

    /// Some iCSee firmware ignores the search, so it's found by address only. An address can pass to another
    /// camera, so before labelling it "already added", read its real serial with the login of each saved camera
    /// at that address (one login attempt each).
    private static func withSerial(_ found: DiscoveredCamera, from saved: [SavedCamera]) -> DiscoveredCamera {
        guard found.kind == .icsee, found.serial == nil else { return found }
        for camera in saved where camera.config.kind == .icsee && camera.config.host == found.host {
            var config = camera.config
            config.port = found.port
            if let serial = try? XMSession.fetchSerial(config) {
                var known = found
                known.serial = serial
                return known
            }
        }
        return found
    }

    private func pick(_ found: DiscoveredCamera) {
        kind = found.kind
        if found.kind == .v380 {
            if let id = found.deviceId { deviceId = String(id) }
        } else {
            host = found.host
            port = String(found.port)
            if let s = found.serial { serial = s }
        }
        detected = nil
        testResult = nil
    }

    private func commit(_ c: SavedCamera) {
        do {
            try onSave(c)
            Diag.log("settings: saved")
        } catch {
            Diag.log("settings: save failed: \(error.localizedDescription)")
            testResult = (false, error.localizedDescription)
        }
    }

    /// iCSee checks over the LAN before saving. An empty password field means either the camera really has
    /// none (offer to set one; required for remote access, the iCSee cloud refuses such cameras) or the
    /// password wasn't entered. Remote access also needs the camera's serial number.
    /// iCSee checks before saving. On this network the camera's own serial number is read (it identifies the
    /// camera; an IP address can pass to another one), the login is checked, and a camera with no password
    /// gets the set-a-password popup (required for remote access: the iCSee cloud refuses such cameras).
    /// Away from it, a remote camera is saved with the serial typed in.
    private func prepareICSee(_ c: SavedCamera) {
        testing = true; testResult = nil
        DispatchQueue.global().async {
            var camera = c
            var failure: String?
            var noPassword = false
            if !camera.config.host.isEmpty {
                do {
                    camera.config.serial = try XMSession.fetchSerial(camera.config) // logs in too
                    noPassword = camera.config.password.isEmpty
                } catch V380Error.wrongPassword {
                    failure = camera.config.password.isEmpty ? "This camera has a password. Enter it above." : "Wrong password."
                } catch {
                    // Offline: fine for a LAN-only camera (checked when it connects); a remote one needs its serial.
                    if camera.config.remote && camera.config.serial.isEmpty {
                        failure = "Couldn't reach the camera on this network to read its serial number. Be on the same Wi-Fi once, or type the serial (iCSee app → device info): \("\(error)".capitalizedFirst)"
                    }
                }
            }
            if failure == nil, camera.config.remote, camera.config.password.isEmpty, !noPassword {
                failure = "Remote access needs the camera's password. If the camera has none, add it once on the same Wi-Fi to set one."
            }
            Diag.log("settings: iCSee check \(failure == nil ? (noPassword ? "no password" : "ok") : "failed")")
            DispatchQueue.main.async {
                testing = false
                serial = camera.config.serial
                if let failure { testResult = (false, failure); return }
                if let other = duplicate(of: camera.config) {
                    let sameSerial = !other.config.serial.isEmpty && !camera.config.serial.isEmpty
                    testResult = (false, sameSerial
                        ? "That camera is already added as “\(other.name)”."
                        : "“\(other.name)” uses this address too, and its serial number isn't known. If the camera there was replaced, edit “\(other.name)” instead (Save reads the new camera's serial), or remove it.")
                    return
                }
                if noPassword { pendingCamera = camera; return }
                commit(camera)
            }
        }
    }

    /// Another saved iCSee camera that is the same device: same serial, or (when either serial is unknown)
    /// the same address. Same address with different serials means the address passed to a new camera.
    private func duplicate(of config: CameraConfig) -> SavedCamera? {
        others.first { other in
            guard other.config.kind == .icsee else { return false }
            let a = other.config.serial, b = config.serial
            if !a.isEmpty && !b.isEmpty { return a.caseInsensitiveCompare(b) == .orderedSame }
            return !config.host.isEmpty && other.config.host.caseInsensitiveCompare(config.host) == .orderedSame
                && other.config.port == config.port
        }
    }

    /// V380: log in (proves the current password), send the change, log in with the new password to check it,
    /// and only then save it.
    private func changeV380Password(_ new: String, done: @escaping (String?) -> Void) {
        guard let saved = camera else { done("Save the camera first."); return }
        DispatchQueue.global().async {
            var message: String?
            do {
                let session = V380Session(config: saved.config)
                session.log = { Diag.log("password \($0)") }
                try session.authenticateAnywhere()
                try session.changePassword(to: new)
                var check = saved.config
                check.password = new
                let verify = V380Session(config: check)
                verify.log = { Diag.log("password check \($0)") }
                do { try verify.authenticateAnywhere() } catch {
                    message = "The camera accepted the change, but logging in with the new password failed (\(error)). Your old password may still work; nothing was saved."
                }
            } catch {
                message = "Couldn't change the password: \("\(error)".capitalizedFirst)"
            }
            Diag.log("settings: V380 password change \(message == nil ? "ok" : "failed")")
            DispatchQueue.main.async {
                done(message)
                guard message == nil else { return }
                var updated = saved
                updated.config.password = new
                password = new
                changingV380Password = false
                commit(updated)
            }
        }
    }

    /// V380 with an empty password field (UNCONFIRMED path): V380 Pro adds cameras found on the LAN as "admin"
    /// with an empty password, so a camera that never had one should accept that login. If it does, offer to set
    /// a password; if it refuses, the camera has one and the user must enter it.
    private func prepareV380(_ c: SavedCamera) {
        testing = true; testResult = nil
        DispatchQueue.global().async {
            var failure: String?
            let session = V380Session(config: c.config)
            session.log = { Diag.log("v380 empty-password check \($0)") }
            do {
                try session.authenticateAnywhere()
            } catch let e as V380Error where e.isCredentialError {
                failure = "This camera has a password. Enter it above."
            } catch {
                failure = "Couldn't reach the camera to check it: \("\(error)".capitalizedFirst)"
            }
            Diag.log("settings: V380 empty-password login \(failure == nil ? "accepted" : "refused")")
            DispatchQueue.main.async {
                testing = false
                if let failure { testResult = (false, failure); return }
                pendingCamera = c
            }
        }
    }

    /// V380 (UNCONFIRMED for cameras without a password): log in with the current (empty) password, change it,
    /// and check a login with the new one. Returns an error message, or nil when it's set.
    private static func setV380Password(_ new: String, on config: CameraConfig) -> String? {
        do {
            let session = V380Session(config: config)
            session.log = { Diag.log("password \($0)") }
            try session.authenticateAnywhere()
            try session.changePassword(to: new)
            var check = config
            check.password = new
            let verify = V380Session(config: check)
            verify.log = { Diag.log("password check \($0)") }
            do { try verify.authenticateAnywhere() } catch {
                return "The camera accepted the change, but logging in with the new password failed (\(error)). Nothing was saved."
            }
            return nil
        } catch {
            return "The camera didn't accept the new password: \("\(error)".capitalizedFirst)"
        }
    }

    /// Sets the new password on the camera (over the LAN), then saves the camera with it.
    private func setPassword(_ new: String, on camera: SavedCamera, done: @escaping (String?) -> Void) {
        DispatchQueue.global().async {
            var message: String?
            if camera.config.kind == .v380 {
                message = Self.setV380Password(new, on: camera.config)
            } else {
                do { try XMSession.changePassword(camera.config, to: new) }
                catch { message = "The camera didn't accept the new password: \("\(error)".capitalizedFirst)" }
            }
            Diag.log("settings: set camera password \(message == nil ? "ok" : "failed")")
            DispatchQueue.main.async {
                done(message)
                guard message == nil else { return }
                var saved = camera
                saved.config.password = new
                password = new
                pendingCamera = nil
                if saved.config.remote && saved.config.serial.isEmpty { prepareICSee(saved) } else { commit(saved) }
            }
        }
    }

    private func test() {
        let c: CameraConfig
        switch validated() {
        case .failure(let e): testResult = (false, e.message); return
        case .success(let valid): c = valid.config
        }
        var config = c
        if config.kind == .icsee && config.remote && config.serial.isEmpty { config.serial = serial }
        testing = true; testResult = nil
        DispatchQueue.global().async {
            // With remote access, try each route on its own so both can be checked from home.
            let routes: [ConnectionRoute?] = config.kind == .icsee && config.remote && !config.serial.isEmpty
                ? (config.host.isEmpty ? [.remote] : [.local, .remote]) : [nil]
            var parts: [String] = [], allOK = true
            for route in routes {
                let session = makeCameraSession(config)
                session.log = { Diag.log("test \($0)") }
                if let route, let xm = session as? XMSession { xm.forcedRoute = route }
                let label = route.map { $0 == .local ? "Local" : "Remote" }
                do {
                    try session.authenticateAnywhere()
                    var ok = label.map { "\($0): OK" } ?? "Camera accepted the login"
                    if config.kind == .icsee && config.password.isEmpty { ok += " (no password set; you'll be asked to set one on Save)" }
                    parts.append(ok)
                } catch {
                    allOK = false
                    parts.append(label.map { "\($0): \(error)" } ?? "\(error)".capitalizedFirst)
                }
                session.close()
            }
            let result = (allOK, parts.joined(separator: " · "))
            Diag.log("test result: \(result.1)")
            DispatchQueue.main.async { testing = false; testResult = result }
        }
    }
}

#if os(macOS)
struct GeneralSettings: View {
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var cacheMessage: String?

    var body: some View {
        Form {
            Section {
                Toggle("Open OpenV380 at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { on in
                        do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
                        catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
                    }
                LabeledContent("Show live view", value: "⌃⌥V")
                LabeledContent("Switch camera", value: "1–9, or 0 for all")
                Button(cacheMessage ?? "Clear Cached Data") { clearCache() }
            } footer: {
                Text("Live and recorded video stream into memory only — they never use disk storage. Clearing just removes the small system cache and the remembered relays; your camera logins are kept.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func clearCache() {
        let freed = SettingsStore.clearCache()
        let mb = ByteCountFormatter.string(fromByteCount: max(freed, 0), countStyle: .file)
        cacheMessage = "Cleared \(mb)"
    }
}

#endif

/// Asks for a password for an iCSee camera that has none, and sets it on the camera.
struct SetPasswordSheet: View {
    /// Remote access is on: the iCSee cloud refuses cameras without a password, so skipping isn't offered.
    let required: Bool
    /// Sets the password; calls back with an error message, or nil once it's set (the sheet then closes).
    var setPassword: (String, @escaping (String?) -> Void) -> Void
    var skip: () -> Void
    var cancel: () -> Void
    /// A V380 camera without a password (wording; the flow is unconfirmed on real hardware).
    var v380 = false
    /// V380 "Change Password": its own wording, no skipping, and the camera's length limit.
    var changeMode = false
    var maxLength: Int? = nil

    @State private var first = ""
    @State private var second = ""
    @State private var reveal = false
    @State private var generated: String?
    @State private var copied = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if changeMode {
                Label("Change camera password", systemImage: "key.fill").font(.headline)
                Text("Sets a new password on the camera through V380's cloud. OpenV380 logs in with the new password to check it before saving it. V380 Pro on your phone will need the new password too.")
                    .fixedSize(horizontal: false, vertical: true)
                Text("Up to \(maxLength ?? 15) characters. Tip: to check that this works with your camera without changing anything, enter the current password as the new one first.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if v380 {
                Label("This camera has no password", systemImage: "lock.open.fill")
                    .font(.headline).foregroundStyle(.orange)
                Text("Anyone who knows its Device ID can log in to it through V380's cloud. Set a password to protect it. OpenV380 sets it through V380's cloud and checks it by logging in. V380 Pro on your phone will need the new password too.")
                    .fixedSize(horizontal: false, vertical: true)
                Label("Unconfirmed: built from V380 Pro's own code, but not yet tested on a V380 camera that has no password.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
            Label("This camera has no password", systemImage: "lock.open.fill")
                .font(.headline).foregroundStyle(.orange)
            Text(required
                 ? "The iCSee cloud refuses remote logins to cameras without a password, so remote access needs one. Anyone on your network can also watch and control the camera until it has one."
                 : "Anyone on your network can watch and control it. Set a password to protect it; it's also needed for remote access.")
                .fixedSize(horizontal: false, vertical: true)
            Text("OpenV380 sets it on the camera over your network. The iCSee phone app will ask for the new password once, so keep it somewhere safe.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 8) {
                if reveal {
                    TextField("New password", text: $first)
                    TextField("Repeat password", text: $second)
                } else {
                    SecureField("New password", text: $first)
                    SecureField("Repeat password", text: $second)
                }
                HStack {
                    Toggle("Show passwords", isOn: $reveal)
                        #if os(macOS)
                        .toggleStyle(.checkbox)
                        #endif
                    Spacer()
                }
            }
            .textFieldStyle(.roundedBorder)

            HStack(spacing: 8) {
                Button("Generate Strong Password") { generate() }
                if let generated {
                    Text(generated).font(.body.monospaced()).textSelection(.enabled).lineLimit(1)
                    Button(copied ? "Copied" : "Copy") {
                        #if os(macOS)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(generated, forType: .string)
                        #else
                        UIPasteboard.general.string = generated
                        #endif
                        copied = true
                    }
                }
            }

            if let error {
                Label(error, systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(required || changeMode ? "Cancel" : "Not Now") { required || changeMode ? cancel() : skip() }
                    .keyboardShortcut(.cancelAction)
                Button(changeMode ? "Change Password" : "Set Password") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || first.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func generate() {
        let alphabet = Array("abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var pick: String
        repeat {
            pick = String((0..<min(16, maxLength ?? 16)).map { _ in alphabet.randomElement()! })
        } while !(pick.contains(where: \.isLowercase) && pick.contains(where: \.isUppercase) && pick.contains(where: \.isNumber))
        first = pick; second = pick; generated = pick; copied = false; error = nil
    }

    private func submit() {
        guard first.count >= (changeMode ? 1 : 6) else { error = changeMode ? "Enter a password." : "Use at least 6 characters."; return }
        if let maxLength, first.count > maxLength { error = "Use at most \(maxLength) characters."; return }
        guard first == second else { error = "The two passwords don't match."; return }
        busy = true; error = nil
        setPassword(first) { message in
            busy = false
            error = message
        }
    }
}

/// Cameras found by Detect, to pick one for the form.
struct DetectedList: View {
    let cameras: [DiscoveredCamera]
    let others: [SavedCamera]
    let current: SavedCamera?
    var onPick: (DiscoveredCamera) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if cameras.isEmpty {
                Text("No cameras found").font(.headline)
                Text("Make sure this Mac is on the same Wi-Fi as the camera and the camera is powered on. You can still enter its details below.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Cameras on this network").font(.headline)
                ForEach(cameras) { camera in
                    Button { onPick(camera) } label: {
                        HStack {
                            Image(systemName: "video.fill").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(camera.name ?? (camera.kind == .v380 ? "V380 camera" : "iCSee / XMEye camera"))
                                Text(detail(camera)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private func detail(_ c: DiscoveredCamera) -> String {
        if c.kind == .v380 {
            var parts = ["V380", c.host]
            if let id = c.deviceId { parts.append("Device ID \(id)") }
            if let added = others.first(where: { $0.config.kind == .v380 && $0.config.deviceId == c.deviceId }) {
                parts.append("already added as “\(added.name)”")
            } else if let current, current.config.kind == .v380, current.config.deviceId == c.deviceId {
                parts.append("this camera")
            }
            return parts.joined(separator: " · ")
        }
        var parts = ["iCSee", c.port == CameraConfig.defaultICSeePort ? c.host : "\(c.host):\(c.port)"]
        let sameCamera = { (config: CameraConfig) -> Bool in
            guard config.kind == .icsee else { return false }
            if let serial = c.serial, !config.serial.isEmpty { return config.serial.caseInsensitiveCompare(serial) == .orderedSame }
            // Serial unknown here but known for the saved camera: the address may have passed to another camera.
            if c.serial == nil && !config.serial.isEmpty { return false }
            return config.host == c.host
        }
        if let added = others.first(where: { sameCamera($0.config) }) {
            parts.append("already added as “\(added.name)”")
        } else if let current, sameCamera(current.config) {
            parts.append("this camera")
        }
        if c.serial != nil { parts.append("serial found") }
        return parts.joined(separator: " · ")
    }
}

/// A password row with an eye button to show or hide what's typed.
struct PasswordField: View {
    let title: String
    @Binding var text: String
    var prompt: Text? = nil
    @State private var revealed = false

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                Group {
                    if revealed {
                        TextField(title, text: $text, prompt: prompt)
                    } else {
                        SecureField(title, text: $text, prompt: prompt)
                    }
                }
                .labelsHidden()
                Button { revealed.toggle() } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye").frame(width: 18)
                }
                .buttonStyle(.borderless)
                .help(revealed ? "Hide password" : "Show password")
            }
        }
    }
}
