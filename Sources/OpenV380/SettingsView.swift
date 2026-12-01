import ServiceManagement
import SwiftUI
import V380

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
                            Text(camera.config.addressLabel).font(.caption).foregroundStyle(.secondary)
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
    @State private var serial: String
    /// The address `serial` belongs to (a serial read from, or detected at, another address isn't reused).
    @State private var serialHost: String
    @State private var detecting = false
    @State private var detected: [DiscoveredCamera]?
    /// The camera turned out to have no password: the camera waiting for one to be set before saving.
    @State private var pendingCamera: SavedCamera?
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
        _remote = State(initialValue: camera?.config.remote ?? false)
        _serial = State(initialValue: camera?.config.serial ?? "")
        _serialHost = State(initialValue: camera?.config.host ?? "")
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
            guard !password.isEmpty else { return .failure("Enter the device password.") }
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
            guard !address.isEmpty else { return .failure("Enter the camera's IP address (iCSee app → camera settings → network).") }
            guard let p = UInt16(portText.isEmpty ? String(CameraConfig.defaultICSeePort) : portText), p > 0 else {
                return .failure("The port must be a number (usually 34567).")
            }
            config.deviceId = 0
            config.host = address
            config.port = p
            config.remote = remote
            // A different camera at this address has a different serial; read it again.
            config.serial = address == serialHost ? serial : ""
        }
        if let duplicate = others.first(where: { $0.config.deviceKey == config.deviceKey }) {
            return .failure(ValidationError("That camera is already added as “\(duplicate.name)”."))
        }
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        config.username = user.isEmpty ? "admin" : user
        config.password = password
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return .success(SavedCamera(id: camera?.id ?? UUID(), name: trimmed.isEmpty ? camera?.name ?? defaultName : trimmed,
                                    config: config))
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
                Picker("Camera type", selection: $kind) {
                    Text("V380 / V380 Pro").tag(CameraKind.v380)
                    Text("iCSee / XMEye").tag(CameraKind.icsee)
                }
                .onChange(of: kind) { _ in testResult = nil }
                TextField("Name", text: $name, prompt: Text(camera?.name ?? defaultName))
                if kind == .v380 {
                    TextField("Device ID", text: $deviceId, prompt: Text("From the V380 Pro app"))
                } else {
                    HStack {
                        TextField("IP address", text: $host, prompt: Text("e.g. 192.168.1.50"))
                        if detecting { ProgressView().controlSize(.small) }
                        Button("Detect") { detect() }
                            .disabled(detecting)
                            .help("Find iCSee / XMEye cameras on this network")
                            .popover(isPresented: Binding(get: { detected != nil }, set: { if !$0 { detected = nil } }),
                                     arrowEdge: .bottom) {
                                DetectedList(cameras: detected ?? [], others: others, current: camera) { pick($0) }
                            }
                    }
                    TextField("Port", text: $port, prompt: Text(String(CameraConfig.defaultICSeePort)))
                }
                TextField("Username", text: $username)
                SecureField("Device password", text: $password, prompt: kind == .icsee ? Text("Often empty") : nil)
                if kind == .icsee {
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
                Button("Test") { test() }.disabled(testing)
                Button(camera == nil ? "Add" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .sheet(item: $pendingCamera) { camera in
            SetPasswordSheet(required: camera.config.remote,
                             setPassword: { new, done in setPassword(new, on: camera, done: done) },
                             skip: { pendingCamera = nil; commit(camera) },
                             cancel: {
                                 pendingCamera = nil
                                 testResult = (false, "Remote access needs a camera password. Turn it off to save without one.")
                             })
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
            let icsee = c.config.kind == .icsee
            if icsee && (c.config.password.isEmpty || (c.config.remote && c.config.serial.isEmpty)) {
                prepareICSee(c)
            } else {
                commit(c)
            }
        }
    }

    private func detect() {
        detecting = true; testResult = nil
        DispatchQueue.global().async {
            let found = XMDiscovery.find()
            Diag.log("settings: detect found \(found.count) camera(s)")
            DispatchQueue.main.async { detecting = false; detected = found }
        }
    }

    private func pick(_ found: DiscoveredCamera) {
        host = found.host
        port = String(found.port)
        if let s = found.serial { serial = s; serialHost = found.host }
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
    private func prepareICSee(_ c: SavedCamera) {
        testing = true; testResult = nil
        DispatchQueue.global().async {
            var camera = c
            var failure: String?
            var noPassword = false
            do {
                if camera.config.remote && camera.config.serial.isEmpty {
                    camera.config.serial = try XMSession.fetchSerial(camera.config) // logs in too
                } else {
                    try XMSession.verifyLogin(camera.config)
                }
                noPassword = camera.config.password.isEmpty
            } catch V380Error.wrongPassword {
                failure = camera.config.password.isEmpty ? "This camera has a password. Enter it above." : "Wrong password."
            } catch {
                // Offline is fine for a LAN-only camera (it's checked when it connects); remote setup needs the LAN once.
                if camera.config.remote {
                    failure = "Couldn't reach the camera on this network to set up remote access (be on the same Wi-Fi once): \("\(error)".capitalizedFirst)"
                }
            }
            Diag.log("settings: iCSee check \(failure == nil ? (noPassword ? "no password" : "ok") : "failed")")
            DispatchQueue.main.async {
                testing = false
                serial = camera.config.serial
                serialHost = camera.config.host
                if let failure { testResult = (false, failure); return }
                if noPassword { pendingCamera = camera; return }
                commit(camera)
            }
        }
    }

    /// Sets the new password on the camera (over the LAN), then saves the camera with it.
    private func setPassword(_ new: String, on camera: SavedCamera, done: @escaping (String?) -> Void) {
        DispatchQueue.global().async {
            var message: String?
            do { try XMSession.changePassword(camera.config, to: new) }
            catch { message = "The camera didn't accept the new password: \("\(error)".capitalizedFirst)" }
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
            let routes: [ConnectionRoute?] = config.kind == .icsee && config.remote && !config.serial.isEmpty ? [.local, .remote] : [nil]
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

/// Asks for a password for an iCSee camera that has none, and sets it on the camera.
struct SetPasswordSheet: View {
    /// Remote access is on: the iCSee cloud refuses cameras without a password, so skipping isn't offered.
    let required: Bool
    /// Sets the password; calls back with an error message, or nil once it's set (the sheet then closes).
    var setPassword: (String, @escaping (String?) -> Void) -> Void
    var skip: () -> Void
    var cancel: () -> Void

    @State private var first = ""
    @State private var second = ""
    @State private var generated: String?
    @State private var copied = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("This camera has no password", systemImage: "lock.open.fill")
                .font(.headline).foregroundStyle(.orange)
            Text(required
                 ? "The iCSee cloud refuses remote logins to cameras without a password, so remote access needs one. Anyone on your network can also watch and control the camera until it has one."
                 : "Anyone on your network can watch and control it. Set a password to protect it; it's also needed for remote access.")
                .fixedSize(horizontal: false, vertical: true)
            Text("OpenV380 sets it on the camera over your network. The iCSee phone app will ask for the new password once, so keep it somewhere safe.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 8) {
                SecureField("New password", text: $first)
                SecureField("Repeat password", text: $second)
            }
            .textFieldStyle(.roundedBorder)

            HStack(spacing: 8) {
                Button("Generate Strong Password") { generate() }
                if let generated {
                    Text(generated).font(.body.monospaced()).textSelection(.enabled).lineLimit(1)
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(generated, forType: .string)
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
                Button(required ? "Cancel" : "Not Now") { required ? cancel() : skip() }
                    .keyboardShortcut(.cancelAction)
                Button("Set Password") { submit() }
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
            pick = String((0..<16).map { _ in alphabet.randomElement()! })
        } while !(pick.contains(where: \.isLowercase) && pick.contains(where: \.isUppercase) && pick.contains(where: \.isNumber))
        first = pick; second = pick; generated = pick; copied = false; error = nil
    }

    private func submit() {
        guard first.count >= 6 else { error = "Use at least 6 characters."; return }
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
                Text("No iCSee / XMEye cameras found").font(.headline)
                Text("Make sure this Mac is on the same Wi-Fi as the camera and the camera is powered on. You can still type its IP address.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Cameras on this network").font(.headline)
                ForEach(cameras) { camera in
                    Button { onPick(camera) } label: {
                        HStack {
                            Image(systemName: "video.fill").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(camera.name ?? "iCSee / XMEye camera")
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
        var parts = [c.port == CameraConfig.defaultICSeePort ? c.host : "\(c.host):\(c.port)"]
        if let added = others.first(where: { $0.config.kind == .icsee && ($0.config.host == c.host || (c.serial != nil && $0.config.serial == c.serial)) }) {
            parts.append("already added as “\(added.name)”")
        } else if let current, current.config.host == c.host {
            parts.append("this camera")
        }
        if c.serial != nil { parts.append("serial found") }
        return parts.joined(separator: " · ")
    }
}
