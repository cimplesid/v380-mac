import CryptoKit
import LocalAuthentication
import Security
import SwiftUI
import UIKit

// MARK: - Storage

/// The unlock pattern, stored only as a salted SHA-256 hash in the Keychain.
enum PatternStore {
    private static let service = "com.openv380.applock"
    private static let account = "pattern"

    private struct Record: Codable { var salt: Data; var hash: Data }

    static var isSet: Bool { read() != nil }

    static func save(_ pattern: [Int]) {
        var salt = Data(count: 16)
        _ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        let record = Record(salt: salt, hash: digest(pattern, salt: salt))
        guard let data = try? JSONEncoder().encode(record) else { return }
        clear()
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                  kSecAttrAccount as String: account, kSecValueData as String: data,
                                  kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        SecItemAdd(add as CFDictionary, nil)
    }

    static func matches(_ pattern: [Int]) -> Bool {
        guard let record = read() else { return false }
        return digest(pattern, salt: record.salt) == record.hash
    }

    static func clear() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                       kSecAttrAccount as String: account] as CFDictionary)
    }

    private static func read() -> Record? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    private static func digest(_ pattern: [Int], salt: Data) -> Data {
        Data(SHA256.hash(data: salt + Data(pattern.map(UInt8.init))))
    }
}

// MARK: - Lock state

/// Locks the app at launch and when it comes back after `lockDelay` in the background.
final class AppLock: ObservableObject {
    @Published private(set) var isLocked: Bool
    @Published private(set) var failures = 0
    @Published private(set) var cooldownUntil: Date?
    /// Seconds in the background before locking again (0 = immediately).
    @Published var lockDelay: Int = UserDefaults.standard.integer(forKey: "appLockDelay") {
        didSet { UserDefaults.standard.set(lockDelay, forKey: "appLockDelay") }
    }
    private var backgroundedAt: Date?

    init() { isLocked = PatternStore.isSet }

    var isEnabled: Bool { PatternStore.isSet }

    func didEnterBackground() { backgroundedAt = Date() }

    func willBecomeActive() {
        guard isEnabled, let since = backgroundedAt else { return }
        backgroundedAt = nil
        if Date().timeIntervalSince(since) >= Double(lockDelay) { isLocked = true }
    }

    /// Returns whether the pattern unlocked the app.
    func tryUnlock(_ pattern: [Int]) -> Bool {
        if let until = cooldownUntil, until > Date() { return false }
        if PatternStore.matches(pattern) {
            isLocked = false; failures = 0; cooldownUntil = nil
            return true
        }
        failures += 1
        if failures % 5 == 0 { cooldownUntil = Date().addingTimeInterval(30) }
        return false
    }

    /// "Forgot pattern": Face ID or the iPhone passcode.
    func unlockWithDeviceOwner() {
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock OpenV380") { ok, _ in
            DispatchQueue.main.async { if ok { self.isLocked = false; self.failures = 0; self.cooldownUntil = nil } }
        }
    }

    func setPattern(_ pattern: [Int]) { PatternStore.save(pattern); objectWillChange.send() }
    func disable() { PatternStore.clear(); isLocked = false; objectWillChange.send() }
}

// MARK: - Pattern pad

/// A 4×4 pattern pad. Dots are 0–15 (row by row). Dots lying exactly on the straight line between two picked
/// dots are picked too, as on Android.
struct PatternPad: View {
    enum Feedback { case none, success, error }
    static let size = 4

    var feedback: Feedback = .none
    var onComplete: ([Int]) -> Void

    @State private var picked: [Int] = []
    @State private var finger: CGPoint?

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let origin = CGPoint(x: (geo.size.width - side) / 2, y: (geo.size.height - side) / 2)
            let n = Self.size
            let centers = (0..<(n * n)).map { i in
                CGPoint(x: origin.x + side * (CGFloat(i % n) + 0.5) / CGFloat(n),
                        y: origin.y + side * (CGFloat(i / n) + 0.5) / CGFloat(n))
            }
            let tint: Color = feedback == .error ? .red : feedback == .success ? .green : .accentColor
            ZStack {
                Path { p in
                    guard let first = picked.first else { return }
                    p.move(to: centers[first])
                    for i in picked.dropFirst() { p.addLine(to: centers[i]) }
                    if let finger { p.addLine(to: finger) }
                }
                .stroke(tint.opacity(0.8), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                ForEach(0..<(n * n), id: \.self) { i in
                    let on = picked.contains(i)
                    ZStack {
                        Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 2).frame(width: 50, height: 50)
                            .opacity(on ? 1 : 0)
                        Circle().fill(on ? tint : Color.secondary).frame(width: on ? 18 : 12, height: on ? 18 : 12)
                    }
                    .position(centers[i])
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    finger = g.location
                    guard let hit = centers.firstIndex(where: { hypot($0.x - g.location.x, $0.y - g.location.y) < side / CGFloat(n * 3) }),
                          !picked.contains(hit) else { return }
                    if let last = picked.last {
                        // Every grid dot exactly on the segment last → hit, in order.
                        let dr = hit / n - last / n, dc = hit % n - last % n
                        var g = 1
                        for k in stride(from: max(abs(dr), abs(dc)), through: 1, by: -1) where dr % k == 0 && dc % k == 0 { g = k; break }
                        for step in stride(from: 1, to: g, by: 1) {
                            let mid = (last / n + dr / g * step) * n + (last % n + dc / g * step)
                            if !picked.contains(mid) { picked.append(mid) }
                        }
                    }
                    picked.append(hit)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                .onEnded { _ in
                    finger = nil
                    let result = picked
                    if !result.isEmpty { onComplete(result) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { picked = [] }
                })
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

// MARK: - Lock screen

struct LockScreen: View {
    @ObservedObject var lock: AppLock
    @State private var feedback: PatternPad.Feedback = .none
    @State private var message = "Draw your pattern to unlock"
    @State private var now = Date()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "lock.fill").font(.system(size: 34)).foregroundStyle(.secondary)
            Text("OpenV380").font(.title2.weight(.semibold))
            Text(cooldownText ?? message).font(.callout)
                .foregroundStyle(feedback == .error || cooldownText != nil ? .red : .secondary)
            PatternPad(feedback: feedback) { pattern in
                if lock.tryUnlock(pattern) {
                    feedback = .success
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                } else {
                    feedback = .error
                    message = "Wrong pattern. Try again."
                    UINotificationFeedbackGenerator().notificationOccurred(.error)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { feedback = .none }
                }
            }
            .frame(maxWidth: 320)
            .padding(.horizontal, 30)
            .disabled(cooldownText != nil)
            Button("Forgot pattern? Use Face ID or passcode") { lock.unlockWithDeviceOwner() }
                .font(.footnote)
            Spacer()
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .onReceive(tick) { now = $0 }
    }

    private var cooldownText: String? {
        guard let until = lock.cooldownUntil, until > now else { return nil }
        return "Too many tries. Try again in \(Int(until.timeIntervalSince(now)) + 1) s."
    }
}

// MARK: - Settings

/// Draw a new pattern twice.
struct SetPatternView: View {
    var onDone: ([Int]) -> Void
    @State private var first: [Int]?
    @State private var feedback: PatternPad.Feedback = .none
    @State private var message = "Draw an unlock pattern (at least 4 dots)"

    var body: some View {
        VStack(spacing: 20) {
            Text(message).font(.callout).foregroundStyle(feedback == .error ? .red : .secondary)
                .multilineTextAlignment(.center)
            PatternPad(feedback: feedback) { pattern in
                if first == nil {
                    guard pattern.count >= 4 else { fail("Connect at least 4 dots. Try again."); return }
                    first = pattern
                    message = "Draw the same pattern again to confirm"
                } else if pattern == first {
                    feedback = .success
                    onDone(pattern)
                } else {
                    first = nil
                    fail("The patterns didn't match. Start again.")
                }
            }
            .frame(maxWidth: 320)
            .padding(.horizontal, 30)
        }
        .padding()
    }

    private func fail(_ text: String) {
        message = text; feedback = .error
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { feedback = .none }
    }
}

/// Settings > App Lock.
struct AppLockSettings: View {
    @ObservedObject var lock: AppLock
    @State private var sheet: Sheet?

    enum Sheet: Identifiable {
        case set, verifyThenChange, verifyThenDisable, change
        var id: Int { hashValue }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Require a pattern", isOn: Binding(
                    get: { lock.isEnabled },
                    set: { on in sheet = on ? .set : .verifyThenDisable }))
                if lock.isEnabled {
                    Button("Change Pattern") { sheet = .verifyThenChange }
                    Picker("Lock after leaving", selection: $lock.lockDelay) {
                        Text("Immediately").tag(0)
                        Text("1 minute").tag(60)
                        Text("5 minutes").tag(300)
                    }
                }
            } footer: {
                Text("When on, OpenV380 asks for your pattern at launch and when you come back to it. If you forget it, unlock with Face ID or your iPhone passcode. The pattern is stored only as a salted hash in this iPhone's Keychain.")
            }
        }
        .navigationTitle("App Lock")
        .sheet(item: $sheet) { which in
            NavigationStack {
                Group {
                    switch which {
                    case .set, .change:
                        SetPatternView { pattern in lock.setPattern(pattern); sheet = nil }
                    case .verifyThenChange, .verifyThenDisable:
                        VerifyPatternView(lock: lock) {
                            if which == .verifyThenDisable { lock.disable(); sheet = nil } else { sheet = .change }
                        }
                    }
                }
                .navigationTitle(which == .verifyThenDisable ? "Turn Off App Lock" : "Unlock Pattern")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { sheet = nil } } }
            }
        }
    }
}

/// Confirms the current pattern before changing or removing it.
struct VerifyPatternView: View {
    @ObservedObject var lock: AppLock
    var onVerified: () -> Void
    @State private var feedback: PatternPad.Feedback = .none
    @State private var message = "Draw your current pattern"

    var body: some View {
        VStack(spacing: 20) {
            Text(message).font(.callout).foregroundStyle(feedback == .error ? .red : .secondary)
            PatternPad(feedback: feedback) { pattern in
                if PatternStore.matches(pattern) { onVerified() } else {
                    message = "Wrong pattern. Try again."; feedback = .error
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { feedback = .none }
                }
            }
            .frame(maxWidth: 320)
            .padding(.horizontal, 30)
        }
        .padding()
    }
}
