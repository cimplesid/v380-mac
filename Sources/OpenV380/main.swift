import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI
import V380

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private var panel: NSPanel?
    private var settingsWindow: NSWindow?
    private var hotKey: HotKey?
    private let model = AppModel(cameras: SettingsStore.loadCameras())
    private var sizeObserver: AnyCancellable?
    private var viewObserver: AnyCancellable?
    /// Which view the live panel shows ("live", "grid" or "recordings"); each remembers its own frame.
    private var panelView = "live"

    func applicationDidFinishLaunching(_ notification: Notification) {
        Diag.log("OpenV380 \(AppVersion.description) launched")
        installEditMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "video.fill", accessibilityDescription: "OpenV380")
            button.target = self
            button.action = #selector(statusClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        hotKey = HotKey(keyCode: kVK_ANSI_V, modifiers: controlKey | optionKey) { [weak self] in self?.toggleLive() }

        if !model.hasCameras { showSettings() }
        let args = CommandLine.arguments
        if args.contains("--recordings") { model.setMode(.recordings) }
        if args.contains("--open") || args.contains("--recordings") { showLive() }
    }

    /// A menu-bar app has no menu bar, but text fields get ⌘X/⌘C/⌘V/⌘A/⌘Z from the main menu's key
    /// equivalents. This menu is never shown; it only makes those shortcuts work (e.g. pasting a password).
    private func installEditMenu() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        let main = NSMenu()
        main.addItem(NSMenuItem(title: "OpenV380", action: nil, keyEquivalent: "")) // app menu slot
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    @objc private func statusClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            let menu = NSMenu()
            menu.addItem(withTitle: "OpenV380 \(AppVersion.description)", action: nil, keyEquivalent: "").isEnabled = false
            menu.addItem(.separator())
            menu.addItem(withTitle: "Show Live View", action: #selector(showLiveAction), keyEquivalent: "")
            menu.addItem(withTitle: "Show Recordings", action: #selector(showRecordingsAction), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "Add Camera…", action: #selector(addCameraAction), keyEquivalent: "")
            menu.addItem(withTitle: "Settings…", action: #selector(showSettingsAction), keyEquivalent: ",")
            menu.addItem(withTitle: "Quit OpenV380", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            menu.items.forEach { if $0.action != #selector(NSApplication.terminate(_:)) { $0.target = self } }
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            toggleLive()
        }
    }

    @objc private func showLiveAction() { model.setMode(.live); showLive() }
    @objc private func showRecordingsAction() { model.setMode(.recordings); showLive() }
    @objc private func showSettingsAction() { showSettings() }
    @objc private func addCameraAction() { showSettings(addingCamera: true) }

    private func toggleLive() {
        if let panel, panel.isVisible { panel.close() } else { showLive() }
    }

    private func showLive() {
        guard model.hasCameras else { showSettings(); return }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        model.windowOpened()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
                            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        panel.title = "OpenV380"
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.level = UserDefaults.standard.object(forKey: "pinned") as? Bool ?? true ? .floating : .normal
        panel.contentAspectRatio = NSSize(width: 16, height: 9)
        panel.minSize = NSSize(width: 420, height: 320)
        panel.backgroundColor = .black
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: CameraView(
            model: model,
            onPinChange: { [weak panel] pinned in panel?.level = pinned ? .floating : .normal },
            onSettings: { [weak self] in self?.showSettings() }
        ))
        panelView = currentPanelView()
        if !WindowFrames.restore(panel, as: panelView), !panel.setFrameUsingName("OpenV380Live") { // older builds' single frame
            if let screen = NSScreen.main?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: screen.maxX - 660, y: screen.maxY - 380))
            }
        }
        // Live, grid and recordings each keep their own place and size: save the one being left, restore the next.
        // (Subscribed before the size observer below, so a camera's aspect ratio is applied after the restore.)
        viewObserver = Publishers.CombineLatest(model.$mode, model.$selection)
            .map { [weak self] _, _ in self?.currentPanelView() ?? "live" }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self, weak panel] view in
                guard let self, let panel, view != self.panelView else { return }
                WindowFrames.save(panel, as: self.panelView)
                self.panelView = view
                WindowFrames.restore(panel, as: view)
            }
        // Match the window to the camera picture once its size is known; the grid fits any window shape (nil).
        sizeObserver = model.$selection
            .map { [weak self] selection -> AnyPublisher<CGSize?, Never> in
                guard case .camera(let id) = selection, let self else { return Just(nil).eraseToAnyPublisher() }
                return self.model.liveController(for: id).$videoSize.compactMap { $0 }.map(Optional.some).eraseToAnyPublisher()
            }
            .switchToLatest()
            .removeDuplicates()
            .sink { [weak panel] size in
                guard let panel else { return }
                guard let size else {
                    panel.contentResizeIncrements = NSSize(width: 1, height: 1) // clears the aspect-ratio lock
                    return
                }
                guard size.width > 0, size.height > 0 else { return }
                panel.contentAspectRatio = size
                let content = panel.contentRect(forFrameRect: panel.frame)
                let wanted = content.width * size.height / size.width
                if abs(wanted - content.height) > 2 {
                    var frame = panel.frameRect(forContentRect: NSRect(x: content.minX, y: content.maxY - wanted,
                                                                       width: content.width, height: wanted))
                    if let screen = panel.screen?.visibleFrame, frame.height > screen.height {
                        let scale = screen.height / frame.height
                        frame.size = NSSize(width: frame.width * scale, height: frame.height * scale)
                    }
                    panel.setFrame(frame, display: true, animate: false)
                }
            }
        return panel
    }

    private func currentPanelView() -> String {
        if model.mode == .recordings { return "recordings" }
        if case .grid = model.selection { return "grid" }
        return "live"
    }

    private func rememberFrame(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === panel { WindowFrames.save(window, as: panelView) }
        if window === settingsWindow { WindowFrames.save(window, as: "settings", originOnly: true) }
    }

    func windowDidMove(_ notification: Notification) { rememberFrame(notification) }
    func windowDidEndLiveResize(_ notification: Notification) { rememberFrame(notification) }
    func windowDidResize(_ notification: Notification) { rememberFrame(notification) }

    func windowWillClose(_ notification: Notification) {
        rememberFrame(notification)
        // Closing the live window drops the connection so the camera's Wi-Fi is not kept busy.
        if (notification.object as? NSWindow) === panel { model.windowClosed() }
        // Rebuild settings each time so it always shows the saved values.
        if (notification.object as? NSWindow) === settingsWindow { settingsWindow = nil }
    }

    private func showSettings(addingCamera: Bool = false) {
        if let settingsWindow {
            // Reopen fresh so it lands on the new-camera form.
            guard addingCamera else {
                NSApp.activate(ignoringOtherApps: true)
                settingsWindow.makeKeyAndOrderFront(nil)
                return
            }
            settingsWindow.close()
        }
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = model.hasCameras ? "OpenV380 Settings" : "Set Up OpenV380"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: SettingsView(model: model, addingCamera: addingCamera, onSaved: { [weak self, weak window] in
            window?.close()
            self?.showLive()
        }, onAllRemoved: { [weak self, weak window] in
            guard let self else { return }
            self.panel?.close()
            window?.close()
            DispatchQueue.main.async { self.showSettings() }
        }))
        if let hosting = window.contentView { window.setContentSize(hosting.fittingSize) }
        if !WindowFrames.restore(window, as: "settings", originOnly: true) { window.center() }
        settingsWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

/// Remembers where each window (and each view of the live panel) was, across launches.
enum WindowFrames {
    private static func key(_ name: String) -> String { "frame.\(name)" }

    static func save(_ window: NSWindow, as name: String, originOnly: Bool = false) {
        guard window.isVisible, !window.styleMask.contains(.fullScreen) else { return }
        let frame = window.frame
        // Keep the top-left corner for fixed-size windows whose height changes with their content.
        let value = originOnly ? NSStringFromPoint(NSPoint(x: frame.minX, y: frame.maxY)) : NSStringFromRect(frame)
        UserDefaults.standard.set(value, forKey: key(name))
    }

    /// Applies the saved frame if it still fits on a connected display; false when there is none to apply.
    @discardableResult
    static func restore(_ window: NSWindow, as name: String, originOnly: Bool = false) -> Bool {
        guard let value = UserDefaults.standard.string(forKey: key(name)) else { return false }
        var frame = window.frame
        if originOnly {
            let topLeft = NSPointFromString(value)
            frame.origin = NSPoint(x: topLeft.x, y: topLeft.y - frame.height)
        } else {
            frame = NSRectFromString(value)
            guard frame.width >= window.minSize.width, frame.height >= 100 else { return false }
        }
        // A display may have been unplugged since: insist that a good part of the title bar is visible somewhere.
        let titleBar = NSRect(x: frame.minX, y: frame.maxY - 30, width: frame.width, height: 30)
        let visible = NSScreen.screens.contains { screen in
            let overlap = screen.visibleFrame.intersection(titleBar)
            return overlap.width >= min(120, frame.width / 2) && overlap.height >= 10
        }
        guard visible else { return false }
        window.setFrame(frame, display: true)
        return true
    }
}
