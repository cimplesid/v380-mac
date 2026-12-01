import CommonCrypto
import CryptoKit
import Foundation

/// Which protocol a camera speaks.
public enum CameraKind: String, Codable, CaseIterable {
    /// V380 / V380 Pro (Macrovideo), reached through V380's cloud relay by device ID.
    case v380
    /// iCSee / XMEye (Xiongmai), reached on the local network by IP address (DVRIP, TCP 34567).
    case icsee
}

public struct CameraConfig: Codable, Equatable {
    public var kind: CameraKind = .v380
    /// iCSee only: the camera's IP address or hostname.
    public var host: String = ""
    public var port: UInt16 = 8800
    /// V380 only (0 for iCSee).
    public var deviceId: UInt32
    public var username: String = "admin"
    public var password: String
    public var hd: Bool = true
    /// iCSee only: the camera's cloud serial number (read from the camera over the LAN).
    public var serial: String = ""
    /// iCSee only: fall back to the iCSee cloud (by `serial`) when the LAN address can't be reached.
    public var remote: Bool = false

    public static let defaultICSeePort: UInt16 = 34567

    public init(port: UInt16 = 8800, deviceId: UInt32, username: String = "admin", password: String, hd: Bool = true) {
        self.port = port; self.deviceId = deviceId
        self.username = username; self.password = password; self.hd = hd
    }

    public init(icseeHost host: String, port: UInt16 = CameraConfig.defaultICSeePort, username: String = "admin",
                password: String, hd: Bool = true) {
        self.kind = .icsee; self.host = host; self.port = port; self.deviceId = 0
        self.username = username; self.password = password; self.hd = hd
    }

    /// Cameras saved before iCSee support have no `kind` or `host`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(CameraKind.self, forKey: .kind) ?? .v380
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try c.decodeIfPresent(UInt16.self, forKey: .port) ?? (kind == .icsee ? Self.defaultICSeePort : 8800)
        deviceId = try c.decodeIfPresent(UInt32.self, forKey: .deviceId) ?? 0
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? "admin"
        password = try c.decodeIfPresent(String.self, forKey: .password) ?? ""
        hd = try c.decodeIfPresent(Bool.self, forKey: .hd) ?? true
        serial = try c.decodeIfPresent(String.self, forKey: .serial) ?? ""
        remote = try c.decodeIfPresent(Bool.self, forKey: .remote) ?? false
    }

    /// Identifies the physical camera (ignores login and stream quality).
    public var deviceKey: String {
        switch kind {
        case .v380: return "v380:\(deviceId)"
        // The serial identifies an iCSee camera; an IP address can pass to another camera (DHCP, a swap).
        case .icsee: return serial.isEmpty ? "icsee:\(host.lowercased()):\(port)" : "icsee-sn:\(serial.lowercased())"
        }
    }

    /// What to show under the camera's name.
    public var addressLabel: String {
        switch kind {
        case .v380: return String(deviceId)
        case .icsee:
            if host.isEmpty { return "iCSee · remote only" }
            return port == Self.defaultICSeePort ? "iCSee · \(host)" : "iCSee · \(host):\(port)"
        }
    }
}

public enum V380Error: Error, CustomStringConvertible {
    case badResponse(String)
    case wrongPassword, wrongUsername, wrongDeviceId
    case loginFailed(UInt32)
    case streamRefused(Int32)
    /// The cloud can't reach the camera (unplugged, no Wi-Fi). Worth retrying later.
    case offline(String)

    public var description: String {
        switch self {
        case .offline(let m): return m
        case .badResponse(let m): return "unexpected reply from camera: \(m)"
        case .wrongPassword: return "wrong camera password"
        case .wrongUsername: return "wrong camera username"
        case .wrongDeviceId: return "wrong device ID"
        case .loginFailed(let c):
            // 1002 comes from the cloud relay, not the camera's credential check — the device is unreachable.
            if c == 1002 { return "camera appears offline (V380's cloud can't reach it right now)" }
            return "camera refused login (code \(c))"
        case .streamRefused(let c): return "camera refused the stream (code \(c))"
        }
    }

    /// Credential errors will not fix themselves by retrying.
    public var isFatal: Bool {
        switch self {
        case .wrongPassword, .wrongUsername, .wrongDeviceId, .loginFailed: return true
        default: return false
        }
    }

    /// Wrong credentials fail identically on every path; other login codes (e.g. a relay's 1002
    /// "device not on this server") are worth retrying against a different relay.
    public var isCredentialError: Bool {
        switch self {
        case .wrongPassword, .wrongUsername, .wrongDeviceId: return true
        default: return false
        }
    }
}

public struct StreamInfo {
    public var width: Int
    public var height: Int
    public var deviceVersion: UInt8
    public var communicationVersion: UInt16
}

public enum MediaKind { case video, audio }

public enum AudioCodec {
    case imaADPCM   // 8 kHz mono, high nibble first (FFmpeg adpcm_ima_ws)
    /// 8 kHz mono IMA ADPCM in self-contained blocks: 4-byte header (int16 sample, step index, 0), then
    /// nibbles low first (WAV style). Newer V380 cameras, after AES decryption.
    case imaADPCMBlock
    case alaw       // G.711 A-law, 8 kHz mono
    case mulaw      // G.711 µ-law, 8 kHz mono
    case pcm16      // 8 kHz mono, little-endian
    case unsupported(UInt16)
}

public struct MediaFrame {
    public var kind: MediaKind
    public var audioCodec: AudioCodec? = nil
    public var isKeyFrame: Bool
    /// Camera-supplied timestamp (milliseconds).
    public var timestamp: UInt64
    public var frameRate: UInt16
    /// Video: H.264/H.265 Annex-B bytestream. Audio: raw codec payload.
    public var payload: [UInt8]
}

/// Talks to a V380 camera over its native TCP protocol (LAN, port 8800).
/// Protocol details follow github.com/PyanSofyan/V380Decoder.
public final class V380Session: CameraSession {
    public let config: CameraConfig
    /// Whether the live stream requested is HD (the SD stream can be swapped for HD, see `hdOnly`).
    private var streamIsHD = true
    /// Cameras whose SD stream turned out undecodable this run; they get HD instead.
    private static var hdOnly = Set<UInt32>()
    private static let hdOnlyLock = NSLock()
    private static func markHDOnly(_ id: UInt32) { hdOnlyLock.lock(); hdOnly.insert(id); hdOnlyLock.unlock() }
    private static func isHDOnly(_ id: UInt32) -> Bool { hdOnlyLock.lock(); defer { hdOnlyLock.unlock() }; return hdOnly.contains(id) }
    /// V380 always goes through the V380 cloud relay.
    public var route: ConnectionRoute? { .remote }
    var socket: TCPSocket?
    var ticket: UInt32 = 0
    var sessionId: UInt32 = 0
    var deviceVersion: UInt8 = 0
    private var communicationVersion: UInt16 = 0
    var mediaKey = [UInt8](repeating: 0, count: 16)
    let lock = NSLock()
    var cancelled = false

    /// The V380 cloud relay this session streams through (set by `connect()`).
    public private(set) var relayIP = ""
    /// Byte 23 of the stream reply: the camera's audio sample bits.
    public private(set) var streamAudioBits: UInt8 = 0
    /// The username the last successful login used (the saved one, or the device ID for some cameras).
    public private(set) var loginUsername: String?

    /// Hostname the relay uses to route to this specific device.
    var cloudHostname: String { "\(config.deviceId).nvdvr.net" }

    // SD-card playback state (see Recordings.swift).
    var playbackNote: UInt8 = 0
    var playbackSegment: UInt32 = 0
    var lastPlaybackFrameId: UInt32 = 0
    var lastPlaybackPacket: UInt16 = 0

    public var log: (String) -> Void = { _ in }

    public init(config: CameraConfig) {
        self.config = config
    }

    public func cancel() {
        lock.lock(); cancelled = true; let s = socket; lock.unlock()
        s?.shutdown()
    }

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    // MARK: - Login (cmd 1167 -> 1168)

    /// Firmware generations differ in three places. Each is only varied when the camera's answer points at it:
    /// - header version byte: an unsupported one gets a -100 reply instead of 1168
    /// - username: 1011 (user not found); newer cameras use the device ID instead of "admin"
    /// - password padding: 1012 (wrong password)
    enum UsernameChoice: String, CaseIterable { case entered, deviceId }
    enum PasswordEncoding: String, CaseIterable {
        case zeroPadded48   // github.com/PyanSofyan/V380Decoder
        case pkcs7Twice     // Macrovideo SDK 6.0 LoginHelper.LoginFromServerEX
    }

    struct LoginVariant: Equatable {
        var version: UInt8
        var username: UsernameChoice
        var password: PasswordEncoding
        var key: String { "h\(version)-\(username.rawValue)-\(password.rawValue)" }
    }

    /// Connection hints are remembered per device, since cameras can differ in firmware and relay.
    /// Before multi-camera support they were global; those are still used as a first guess.
    private func hint(_ name: String) -> String? {
        UserDefaults.standard.string(forKey: "\(name).\(config.deviceId)") ?? UserDefaults.standard.string(forKey: name)
    }

    private func rememberHint(_ name: String, _ value: String) {
        UserDefaults.standard.set(value, forKey: "\(name).\(config.deviceId)")
    }

    /// Logs in, starting with the variant that worked last time.
    public func authenticate() throws {
        let remembered = hint("v380.loginVariant")
        var versions: [UInt8] = [31, 2]
        var usernames = UsernameChoice.allCases
        var passwords = PasswordEncoding.allCases
        if let r = remembered {
            if r.hasPrefix("h2-") { versions.reverse() }
            if r.contains("-deviceId-") { usernames.reverse() }
            if r.hasSuffix("pkcs7Twice") { passwords.reverse() }
        }
        // Nothing to vary if the user typed the device ID as the username.
        if config.username == String(config.deviceId) { usernames = [.entered] }

        var lastError: Error = V380Error.wrongUsername
        versionLoop: for version in versions {
            userLoop: for username in usernames {
                for password in passwords {
                    let variant = LoginVariant(version: version, username: username, password: password)
                    do {
                        try authenticate(variant)
                        if variant.key != remembered { rememberHint("v380.loginVariant", variant.key) }
                        return
                    } catch V380Error.wrongUsername {
                        lastError = V380Error.wrongUsername
                        continue userLoop
                    } catch V380Error.wrongPassword {
                        lastError = V380Error.wrongPassword
                        continue
                    } catch V380Error.badResponse(let detail) {
                        lastError = V380Error.badResponse(detail)
                        continue versionLoop
                    } catch V380Error.loginFailed(let code) {
                        // e.g. relay 1002: unclear which field is at fault, so keep trying every variant.
                        lastError = V380Error.loginFailed(code)
                        continue
                    }
                }
                // Every password encoding was refused for this username; another username will not help.
                if case V380Error.wrongPassword = lastError { break versionLoop }
            }
            // On a bad-header or unroutable (e.g. 1002) reply, still try the other header version.
            switch lastError {
            case V380Error.badResponse, V380Error.loginFailed: continue
            default: break versionLoop
            }
        }
        throw lastError
    }

    /// Logs in through a V380 cloud relay (the same path the phone uses off-LAN).
    /// On success `relayIP` is set so later sockets reuse it. `shouldStop` bails out between attempts.
    public func authenticateAnywhere(shouldStop: () -> Bool = { false }) throws {
        var lastError: Error = SocketError.connectFailed("no relay reachable")

        func attempt(_ ip: String) throws -> Bool {
            if shouldStop() { return false }
            relayIP = ip
            do {
                try authenticate()
                rememberHint("v380.relay", ip)
                log("[connect] using cloud relay \(ip)")
                return true
            } catch let e as V380Error where e.isCredentialError {
                throw e // wrong user/pass/device fails on every relay
            } catch {
                lastError = error
                return false
            }
        }

        // Try the relay that worked last time first (avoids a dispatch round-trip).
        let cached = hint("v380.relay")
        if let cached, try attempt(cached) { return }
        // Then fresh relays from the dispatch server.
        if !shouldStop() {
            let relays = (try? CloudDispatch.relayIPs(deviceId: config.deviceId)) ?? []
            for ip in relays where ip != cached && !shouldStop() {
                if try attempt(ip) { return }
            }
        }
        throw lastError
    }

    private func authenticate(_ variant: LoginVariant) throws {
        let s = try TCPSocket(host: relayIP, port: config.port, timeout: 5)
        defer { s.close() }

        let username = variant.username == .deviceId ? String(config.deviceId) : config.username
        let pw = Self.encryptPassword(config.password, encoding: variant.password)
        var cmd = [UInt8](repeating: 0, count: 520)
        cmd.putU32(1167, at: 0)
        cmd[8] = variant.version
        cmd.putU32(1, at: 9)
        cmd.putU32(config.deviceId, at: 13)
        // Cloud relay: identify the target device by hostname/port so the relay can route to it.
        cmd.putU32(1022, at: 4)
        cmd.putASCII(cloudHostname, at: 17, max: 50)
        cmd.putU32(UInt32(config.port), at: 67)
        cmd.putASCII(username, at: 71, max: 32)
        cmd.replaceSubrange(103..<(103 + pw.count), with: pw)
        try s.write(cmd)

        var resp = try s.readSome(max: 512, timeout: 8)
        while resp.count < 256, (try? s.waitReadable(0.4)) == true {
            resp += try s.readSome(max: 512 - resp.count, timeout: 0.4)
        }
        // Only the command/result header is logged; later bytes can hold the session ticket.
        let name = "h\(variant.version) user=\(variant.username.rawValue) pw=\(variant.password.rawValue)"
        log("[auth] \(name): \(resp.count) bytes, header \(Array(resp.prefix(8)).hex)")
        guard resp.count >= 8 else { throw V380Error.badResponse("\(resp.count)-byte login reply") }
        guard resp.u32(0) == 1168 else {
            throw V380Error.badResponse("login rejected with code \(Int32(bitPattern: resp.u32(0)))")
        }
        switch resp.u32(4) {
        case 1001: guard resp.count >= 23 else { throw V380Error.badResponse("short login reply") }
        case 1011: throw V380Error.wrongUsername
        case 1012: throw V380Error.wrongPassword
        case 1018: throw V380Error.wrongDeviceId
        case let code: throw V380Error.loginFailed(code)
        }
        deviceVersion = resp[12]
        ticket = resp.u32(13)
        sessionId = resp.u32(17)
        if deviceVersion > 30 {
            mediaKey.putU32(ticket, at: 0)
            mediaKey.putU64(0x6181_2346_2c14_795c, at: 4)
            mediaKey.putU32(0x8280_0df0, at: 12)
        }
        loginUsername = username
        log("[auth] ok \(name) deviceVersion=\(deviceVersion) deviceType=\(resp[21]) camType=\(resp[22])")
    }

    // MARK: - Password change (cmd 118 -> 218)

    /// The longest new password the camera can take: its ciphertext field holds 32 bytes, which PKCS7 fills
    /// at 16 characters (V380 Pro copies only 32 bytes, so longer passwords would arrive cut off).
    public static let maxPasswordLength = 15

    /// Tools: use this relay without logging in (e.g. to test a request that proves the password itself).
    public func useRelay(_ ip: String) { relayIP = ip }

    /// Changes the camera's password through the V380 cloud relay, as V380 Pro 2.2.92 does
    /// (DeviceAccountSetting.setAccountMessageMRServerEX). Call after `authenticateAnywhere()` (it uses the
    /// relay that login found, and proves the current password). The 256-byte request:
    /// 0 cmd 118 · 4 client type · 8 "<id>.nvdvr.net" · 58 port · 62 username · 94 marker 7F 6F 5F 64 ·
    /// 98 salt (16 chars) ·
    /// 114 old-password ciphertext[0..<12] · 126 user ID · 130 new username · 162 new-password ciphertext (32) ·
    /// 194 device ID · 198 old-password ciphertext[12...]. Each ciphertext is AES/ECB/PKCS7 with the static key,
    /// then with the salt. Reply: 218, then 1001 = done, or an error in the next field.
    public func changePassword(to newPassword: String) throws {
        guard !newPassword.isEmpty, newPassword.utf8.count <= Self.maxPasswordLength else {
            throw V380Error.badResponse("the new password must be 1–\(Self.maxPasswordLength) characters")
        }
        guard !relayIP.isEmpty else { throw SocketError.connectFailed("log in first (no relay)") }
        // V380 Pro's order: the relay request (118); when that gets no reply, the session request (318, proven
        // by the login ticket) to the relay address and then to the camera on the LAN.
        do {
            try changePasswordViaRelay(to: newPassword)
            return
        } catch SocketError.timeout {
            log("[password] no reply to 118; trying 318 with the login ticket")
        }
        var targets = [relayIP]
        if let lan = V380Discovery.find(seconds: 2).first(where: { $0.deviceId == config.deviceId })?.host { targets.append(lan) }
        var lastError: Error = SocketError.timeout
        for (n, host) in targets.enumerated() {
            do {
                try changePasswordWithTicket(to: newPassword, host: host)
                return
            } catch let e as V380Error {
                throw e // the camera answered: a real refusal
            } catch {
                log("[password] 318 via \(n == 0 ? "relay" : "LAN") failed: \(error)")
                lastError = error
            }
        }
        throw lastError
    }

    /// Command 318 (V380 Pro: setAccountMessageServerEX): no old password; the login ticket proves the session.
    /// 256 bytes: 0 cmd 318 · 4 device ID · 8 = 1 · 9 ticket · 13 new username · 45 salt · 61 new-password
    /// ciphertext. Reply: 418, then 1001 = done.
    private func changePasswordWithTicket(to newPassword: String, host: String) throws {
        let staticKey = Array("macrovideo+*#!^@".utf8)
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789".utf8)
        let salt = (0..<16).map { _ in alphabet.randomElement()! }
        let sealed = aesECBEncryptPKCS7(aesECBEncryptPKCS7(Array(Self.devicePassword(newPassword).utf8), key: staticKey), key: salt)
        var p = [UInt8](repeating: 0, count: 256)
        p.putU32(318, at: 0)
        p.putU32(config.deviceId, at: 4)
        p[8] = 1
        p.putU32(ticket, at: 9)
        p.putASCII(loginUsername ?? config.username, at: 13, max: 32) // the account's name, unchanged
        p.replaceSubrange(45..<61, with: salt)
        p.replaceSubrange(61..<(61 + min(sealed.count, 256 - 61)), with: sealed.prefix(256 - 61))
        let s = try TCPSocket(host: host, port: config.port, timeout: 5)
        defer { s.close() }
        try s.write(p)
        var reply = try s.readSome(max: 256, timeout: 8)
        while reply.count < 12, (try? s.waitReadable(1)) == true { reply += try s.readSome(max: 256 - reply.count, timeout: 1) }
        guard reply.count >= 12, reply.u32(0) == 418 else {
            throw SocketError.io("unexpected 318 reply \(Array(reply.prefix(8)).hex)")
        }
        let value = reply.u32(4), detail = reply.u32(8)
        log("[password] 318 reply \(value)/\(detail)")
        guard value == 1001 else {
            switch detail {
            case 1011: throw V380Error.wrongUsername
            case 1012: throw V380Error.wrongPassword
            case 1013: throw V380Error.badResponse("the camera says this login may not change the password")
            default: throw V380Error.badResponse("camera refused the new password (\(value)/\(detail))")
            }
        }
    }

    /// Renames the camera's account, keeping its password (repair tool: an earlier build renamed an account
    /// from the device ID to "admin"). Call after `authenticateAnywhere()`.
    public func renameAccount(to newUsername: String) throws {
        guard !relayIP.isEmpty else { throw SocketError.connectFailed("log in first (no relay)") }
        try changePasswordViaRelay(to: config.password, renameTo: newUsername)
    }

    /// Command 118 through the cloud relay (V380 Pro: setAccountMessageMRServerEX).
    private func changePasswordViaRelay(to newPassword: String, renameTo: String? = nil) throws {
        // The username the login worked with first (some cameras take the device ID, not "admin"), then the other.
        var usernames = [loginUsername ?? config.username]
        for u in [config.username, String(config.deviceId)] where !usernames.contains(u) { usernames.append(u) }
        var lastError: Error = V380Error.badResponse("no reply")
        for username in usernames {
            let s = try TCPSocket(host: relayIP, port: config.port, timeout: 5)
            defer { s.close() }
            try s.write(Self.passwordChangeRequest(deviceId: config.deviceId, host: cloudHostname, port: UInt32(config.port),
                                                   // Same as the current username: V380 Pro sends the account's
                                                   // name in both fields. Sending "admin" here renamed a camera
                                                   // whose account is its device ID, locking V380 Pro out.
                                                   username: username, newUsername: renameTo ?? username,
                                                   oldPassword: config.password, newPassword: newPassword))
            var reply: [UInt8]
            do {
                reply = try s.readSome(max: 412, timeout: 6)
            } catch SocketError.timeout {
                // Seen when the camera doesn't know the username: it stays silent. Try the next one.
                log("[password] no reply for username \(username == String(config.deviceId) ? "device ID" : "as saved")")
                lastError = SocketError.timeout
                continue
            }
            while reply.count < 12, (try? s.waitReadable(1)) == true { reply += try s.readSome(max: 412 - reply.count, timeout: 1) }
            guard reply.count >= 12, reply.u32(0) == 218 else {
                throw V380Error.badResponse("password change reply \(Array(reply.prefix(8)).hex)")
            }
            let value = reply.u32(4), detail = reply.u32(8)
            log("[password] reply \(value)/\(detail) (username \(username == config.username ? "as saved" : "device ID"))")
            if value == 1001 { return }
            switch detail {
            case 1011: lastError = V380Error.wrongUsername; continue // try the next username
            case 1012: throw V380Error.wrongPassword
            case 1013: throw V380Error.badResponse("the camera says this login may not change the password")
            default: throw V380Error.badResponse("camera refused the new password (\(value)/\(detail))")
            }
        }
        throw lastError
    }

    static func passwordChangeRequest(deviceId: UInt32, host: String, port: UInt32, username: String, newUsername: String,
                                      oldPassword: String, newPassword: String) -> [UInt8] {
        let staticKey = Array("macrovideo+*#!^@".utf8)
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789".utf8)
        let salt = (0..<16).map { _ in alphabet.randomElement()! }
        let seal = { (pw: String) in aesECBEncryptPKCS7(aesECBEncryptPKCS7(Array(Self.devicePassword(pw).utf8), key: staticKey), key: salt) }
        let old = seal(oldPassword), new = seal(newPassword)
        var p = [UInt8](repeating: 0, count: 256)
        p.putU32(118, at: 0)
        p.putU32(1022, at: 4) // client type, as in our relay login
        p.putASCII(host, at: 8, max: 50)
        p.putU32(port, at: 58)
        p.putASCII(username, at: 62, max: 32)
        p.replaceSubrange(94..<98, with: [0x7F, 0x6F, 0x5F, 0x64]) // marks the encrypted-password format
        p.replaceSubrange(98..<114, with: salt)
        p.replaceSubrange(114..<126, with: old.prefix(12))
        p.putU32(0, at: 126) // user ID: V380 Pro always sends 0
        p.putASCII(newUsername, at: 130, max: 32) // the account's username, unchanged
        p.replaceSubrange(162..<194, with: new.prefix(32))
        p.putU32(deviceId, at: 194)
        let rest = Array(old.dropFirst(12).prefix(256 - 198))
        p.replaceSubrange(198..<(198 + rest.count), with: rest)
        return p
    }

    /// V380 Pro's GlobalDefines.changeDevPwd: passwords over 28 characters are sent as base64(md5_16).
    static func devicePassword(_ pw: String) -> String {
        guard pw.count > 28 else { return pw }
        let hex = Insecure.MD5.hash(data: Data(pw.utf8)).map { String(format: "%02x", $0) }.joined()
        let md5_16 = String(hex.dropFirst(8).prefix(16))
        return Data(md5_16.utf8).base64EncodedString()
    }

    /// 16-byte random key followed by the password encrypted with the static key, then with the random key.
    static func encryptPassword(_ pw: String, encoding: PasswordEncoding) -> [UInt8] {
        let staticKey = Array("macrovideo+*#!^@".utf8)
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789".utf8)
        let randomKey = (0..<16).map { _ in alphabet.randomElement()! }
        let pwBytes = Array(pw.utf8)
        switch encoding {
        case .zeroPadded48:
            var block = [UInt8](repeating: 0, count: 48)
            let n = min(pwBytes.count, 48)
            block.replaceSubrange(0..<n, with: pwBytes.prefix(n))
            aesECB(CCOperation(kCCEncrypt), key: staticKey, data: &block, offset: 0, count: 48)
            aesECB(CCOperation(kCCEncrypt), key: randomKey, data: &block, offset: 0, count: 48)
            return randomKey + block
        case .pkcs7Twice:
            // Java "AES/ECB/PKCS5Padding" applied twice, as in the SDK.
            let once = aesECBEncryptPKCS7(pwBytes, key: staticKey)
            return randomKey + Array(aesECBEncryptPKCS7(once, key: randomKey).prefix(64))
        }
    }


    // MARK: - Live stream (cmd 301 -> 401, then 303)

    /// Opens the media socket and starts the live stream. Call `authenticate()` first.
    public func startLive() throws -> StreamInfo {
        let s = try TCPSocket(host: relayIP, port: config.port, timeout: 5)
        lock.lock(); socket = s; let wasCancelled = cancelled; lock.unlock()
        if wasCancelled { s.shutdown() }

        var cmd = [UInt8](repeating: 0, count: 256)
        cmd.putU32(301, at: 0)
        cmd.putU32(1022, at: 4)
        cmd.putASCII(cloudHostname, at: 8, max: 50)
        cmd.putU32(UInt32(config.port), at: 58)
        cmd.putU32(config.deviceId, at: 62)
        cmd.putU32(ticket, at: 66)
        cmd.putU32(sessionId, at: 70)
        streamIsHD = config.hd || Self.isHDOnly(config.deviceId)
        cmd.putU32(streamIsHD ? 1 : 0, at: 74)
        cmd[78] = 20
        cmd.putU32(1, at: 79)
        try s.write(cmd)

        var resp = try s.readSome(max: 412, timeout: 8)
        // The reply can arrive split across TCP segments; collect the rest if it is still trickling in.
        while resp.count < 26, (try? s.waitReadable(0.3)) == true {
            resp += try s.readSome(max: 412 - resp.count, timeout: 0.3)
        }
        guard resp.count >= 8, resp.u32(0) == 401 else {
            throw V380Error.badResponse("stream login \(Array(resp.prefix(16)).hex)")
        }
        let result = Int32(bitPattern: resp.u32(4))
        if result == -11 || result == -12 { throw V380Error.streamRefused(result) }

        // The actual frame size is re-derived from the H.26x stream, so defaults are fine here.
        let info = StreamInfo(width: 1280, height: 720, deviceVersion: deviceVersion, communicationVersion: 0)
        // Byte 23: audio sample bits (16 = IMA-ADPCM blocks on newer cameras, per github.com/gwabbey/v380-pro).
        streamAudioBits = resp.count > 23 ? resp[23] : 0
        log("[stream] cloud login ok (\(resp.count)-byte reply, audio byte23=\(streamAudioBits), bytes20-27=\(Array(resp.dropFirst(20).prefix(8)).hex))")
        var start = [UInt8](repeating: 0, count: 256)
        start.putU32(303, at: 0)
        start.putU16(0x3001, at: 4)
        try s.write(start)
        return info
    }

    /// Blocks, delivering frames until cancelled or the connection fails.
    public func receiveFrames(_ onFrame: (MediaFrame) -> Void) throws {
        guard let s = socket else { throw SocketError.closed }
        let decrypt = deviceVersion > 30
        var loggedUndecodable = false, undecodable = 0
        var header = [UInt8](repeating: 0, count: 12)
        var chunk = [UInt8](repeating: 0, count: 65536)
        var video: [UInt8] = [], videoTotal: UInt16 = 0
        var audio: [UInt8] = [], audioTotal: UInt16 = 0
        var nextAudioFragment = -1
        video.reserveCapacity(512_000)

        while !isCancelled {
            try s.readExact(into: &header, count: 1, timeout: 10)
            guard header[0] == 0x7F else { continue } // resync byte by byte
            try s.readExact(into: &header, offset: 1, count: 11, timeout: 10)

            let type = header[1]
            let total = header.u16(3), cur = header.u16(5), len = Int(header.u16(7))
            guard len > 0, len <= 20000, total > 0, cur < total else { continue }
            try s.readExact(into: &chunk, count: len, timeout: 10)

            switch type {
            case 0x00, 0x01, 0x28, 0x29:
                if cur == 0 || total != videoTotal { video.removeAll(keepingCapacity: true); videoTotal = total }
                video.append(contentsOf: chunk[0..<len])
                guard cur == total - 1 else { continue }
                defer { video.removeAll(keepingCapacity: true) }
                guard video.count > 16 else { continue }

                var payload = Array(video[16...])
                let raw = payload
                if decrypt {
                    if communicationVersion == 21 { decryptPre2k(&payload) } else { decryptVideo(&payload) }
                }
                guard let start = Self.findStartCode(payload) else {
                    undecodable += 1
                    if !loggedUndecodable {
                        loggedUndecodable = true
                        log("[video] undecodable \(streamIsHD ? "HD" : "SD") frame type=\(type) len=\(payload.count) raw=\(Array(raw.prefix(16)).hex)")
                    }
                    // Seen on a V380 whose SD stream (frame types 0x28/0x29) uses a key we don't know while HD
                    // decodes fine: switch this camera to HD and let the caller reconnect.
                    if !streamIsHD && undecodable >= 15 {
                        Self.markHDOnly(config.deviceId)
                        log("[video] SD stream can't be decoded; using HD for this camera")
                        throw V380Error.badResponse("this camera's SD stream can't be decoded; reconnecting in HD")
                    }
                    continue
                }
                undecodable = 0
                if start > 0 { payload.removeFirst(start) }
                onFrame(MediaFrame(kind: .video, isKeyFrame: type == 0x00 || type == 0x28,
                                   timestamp: video.u64(8), frameRate: video.u16(6), payload: payload))

            case 0x1A:
                if cur == 0 || total != audioTotal { audio.removeAll(keepingCapacity: true); audioTotal = total }
                audio.append(contentsOf: chunk[0..<len])
                guard cur == total - 1 else { continue }
                defer { audio.removeAll(keepingCapacity: true) }
                guard audio.count > 16 else { continue }
                var payload = Array(audio[16...])
                if decrypt {
                    if communicationVersion == 21 { decryptPre2k(&payload) }
                    else { aesECB(CCOperation(kCCDecrypt), key: mediaKey, data: &payload, offset: 0, count: payload.count / 16 * 16) }
                }
                onFrame(MediaFrame(kind: .audio, audioCodec: .alaw, isKeyFrame: false, timestamp: audio.u64(8),
                                   frameRate: audio.u16(6), payload: payload))

            case 0x16:
                // Older IMA ADPCM audio: fragments must arrive in order, and the frame has a 20-byte header.
                if cur == 0 { audio.removeAll(keepingCapacity: true); audioTotal = total; nextAudioFragment = 0 }
                guard total == audioTotal, cur == nextAudioFragment else {
                    audio.removeAll(keepingCapacity: true); nextAudioFragment = -1; continue
                }
                audio.append(contentsOf: chunk[0..<len])
                nextAudioFragment += 1
                guard cur == total - 1 else { continue }
                defer { audio.removeAll(keepingCapacity: true); nextAudioFragment = -1 }
                guard audio.count > 20 else { continue }
                if decrypt && audio.count >= 16 + 32 {
                    // Newer cameras: a 16-byte header, then the AES-ECB-encrypted ADPCM block (256 bytes seen),
                    // decrypted with the session's media key.
                    var body = Array(audio[16...])
                    aesECB(CCOperation(kCCDecrypt), key: mediaKey, data: &body, offset: 0, count: body.count / 16 * 16)
                    onFrame(MediaFrame(kind: .audio, audioCodec: .imaADPCMBlock, isKeyFrame: false, timestamp: audio.u64(8),
                                       frameRate: audio.u16(6), payload: body))
                    continue
                }
                // Live 0x16 audio is IMA ADPCM with a 20-byte header (may be encrypted on some firmware).
                onFrame(MediaFrame(kind: .audio, audioCodec: .imaADPCM, isKeyFrame: false, timestamp: audio.u64(8),
                                   frameRate: audio.u16(6), payload: Array(audio[20...])))

            case 0x5B:
                continue
            default:
                log("[frame] unknown type 0x\(String(type, radix: 16)) len=\(len)")
            }
        }
    }

    public func close() {
        lock.lock(); let s = socket; socket = nil; lock.unlock()
        s?.close()
    }

    // MARK: - Camera controls (16-byte packets on the live stream socket, as in V380Decoder)

    public typealias Light = CameraLight

    /// Turns the camera's white light on/off/auto. Only meaningful while the live stream is running.
    public func setLight(_ mode: Light) {
        let sub: UInt8 = mode == .on ? 0xe9 : (mode == .off ? 0xea : 0xeb) // 1001 on, 1002 off, 1003 auto
        sendControl([0xc4, 0, 0, 0, sub, 0x03, 0, 0, 0, 0x01, 0, 0, 0, 0, 0, 0])
    }

    public typealias PTZ = PTZDirection

    /// Starts moving the camera in a direction. Send `ptzStop()` to stop (press-and-hold model).
    public func ptzMove(_ direction: PTZ) {
        // x/y are 1000 = centre, 1001 = left, 1002 = right, 1003 = up, 1004 = down.
        let x: UInt16 = direction == .left ? 1001 : (direction == .right ? 1002 : 1000)
        let y: UInt16 = direction == .up ? 1003 : (direction == .down ? 1004 : 1000)
        sendPTZ(x: x, y: y)
    }

    public func ptzStop() { sendPTZ(x: 1000, y: 1000) }

    private func sendPTZ(x: UInt16, y: UInt16) {
        var b = [UInt8](repeating: 0, count: 16)
        b[0] = 0xaa
        b.putU16(1000, at: 4)
        b.putU16(1000, at: 6)
        b.putU16(x, at: 8)
        b.putU16(y, at: 10)
        b[14] = 0x01
        sendControl(b)
    }

    private func sendControl(_ bytes: [UInt8]) {
        lock.lock(); let s = socket; lock.unlock()
        try? s?.write(bytes)
    }

    /// Decrypts recorded media (AES-ECB with the session key over whole 16-byte blocks) when the firmware encrypts it.
    func decryptMedia(_ payload: [UInt8]) -> [UInt8] {
        guard usesEncryptedMedia else { return payload }
        var d = payload
        aesECB(CCOperation(kCCDecrypt), key: mediaKey, data: &d, offset: 0, count: d.count / 16 * 16)
        return d
    }

    public var usesEncryptedMedia: Bool { deviceVersion > 30 }

    /// Only the first 64 bytes of every 80 are encrypted.
    func decryptVideo(_ d: inout [UInt8]) {
        var off = 0
        while off + 64 <= d.count {
            aesECB(CCOperation(kCCDecrypt), key: mediaKey, data: &d, offset: off, count: 64)
            off += 80
        }
    }

    private func decryptPre2k(_ d: inout [UInt8]) {
        aesECB(CCOperation(kCCDecrypt), key: mediaKey, data: &d, offset: 0, count: d.count / 16 * 16)
    }

    /// Index of an Annex-B start code (00 00 01 / 00 00 00 01) within the first 16 bytes.
    static func findStartCode(_ p: [UInt8]) -> Int? {
        guard p.count > 3 else { return nil }
        for i in 0..<min(16, p.count - 3) where p[i] == 0 && p[i + 1] == 0 && p[i + 2] == 1 {
            return (i > 0 && p[i - 1] == 0) ? i - 1 : i
        }
        return nil
    }
}
