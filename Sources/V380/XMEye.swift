import CryptoKit
import Foundation

// iCSee / XMEye cameras (Hangzhou Xiongmai firmware), spoken to directly on the local network over
// "DVRIP" (also called NetSurveillance / Sofia), TCP 34567. Layouts follow github.com/OpenIPC/python-dvr
// and github.com/AlexxIT/go2rtc (pkg/dvrip).
//
// Every packet: a 20-byte little-endian header, then the body.
//   0  0xFF   1 version (0)   2-3 reserved   4 session id (u32)   8 sequence (u32)
//   12 total packets   13 current packet   14 message id (u16)   16 body length (u32)
// Commands and replies are JSON bodies ending in "\n\0". Media arrives as a byte stream split across
// packets, made of frames that each start with 00 00 01 Fx (see XMFrameParser).

enum XMMessage {
    static let login: UInt16 = 1000
    static let logout: UInt16 = 1002
    static let keepAlive: UInt16 = 1006
    static let setConfig: UInt16 = 1040
    static let getConfig: UInt16 = 1042
    static let ptz: UInt16 = 1400
    static let monitorStart: UInt16 = 1410
    static let monitorClaim: UInt16 = 1413
    static let playback: UInt16 = 1420
    static let playbackClaim: UInt16 = 1424
    static let talkStart: UInt16 = 1430
    static let talkData: UInt16 = 1432
    static let talkClaim: UInt16 = 1434
    static let fileQuery: UInt16 = 1440
    static let systemInfo: UInt16 = 1020
    static let changePassword: UInt16 = 1488
}

/// One logged-in DVRIP connection to the camera: TCP on the LAN, or an XMCloud stream over the internet.
final class XMConnection {
    let socket: XMByteStream
    private(set) var session: UInt32 = 0
    private(set) var aliveInterval: TimeInterval = 20
    private var sequence: UInt32 = 0
    private let writeLock = NSLock()
    private var lastKeepAlive = Date()
    var log: (String) -> Void = { _ in }

    init(host: String, port: UInt16, timeout: TimeInterval = 5) throws {
        socket = try TCPSocket(host: host, port: port, timeout: timeout)
    }

    init(stream: XMByteStream) {
        socket = stream
    }

    var sessionHex: String { String(format: "0x%08X", session) }

    // MARK: Writing

    func sendRaw(_ message: UInt16, _ body: [UInt8]) throws {
        var packet = [UInt8](repeating: 0, count: 20)
        packet[0] = 0xFF
        writeLock.lock(); defer { writeLock.unlock() }
        packet.putU32(session, at: 4)
        packet.putU32(sequence, at: 8)
        packet.putU16(message, at: 14)
        packet.putU32(UInt32(body.count), at: 16)
        sequence &+= 1
        try socket.write(packet + body)
    }

    func send(_ message: UInt16, _ json: [String: Any]) throws {
        // Unescaped slashes: recording file names are paths, and not every firmware un-escapes "\/".
        let data = try JSONSerialization.data(withJSONObject: json, options: [.withoutEscapingSlashes])
        try sendRaw(message, Array(data) + [0x0A, 0x00])
    }

    /// `{"Name": name, "SessionID": …, name: body}` — the shape of nearly every command.
    func command(_ message: UInt16, _ name: String, _ body: Any? = nil) throws {
        var json: [String: Any] = ["Name": name, "SessionID": sessionHex]
        if let body { json[name] = body }
        try send(message, json)
    }

    // MARK: Reading

    struct Packet {
        var message: UInt16
        var body: [UInt8]
        /// Replies to commands are JSON; media is binary.
        var isJSON: Bool { body.first == UInt8(ascii: "{") }
    }

    func readPacket(timeout: TimeInterval) throws -> Packet {
        var header = [UInt8](repeating: 0, count: 20)
        try socket.readExact(into: &header, offset: 0, count: 20, timeout: timeout)
        guard header[0] == 0xFF else { throw V380Error.badResponse("iCSee packet header \(Array(header.prefix(8)).hex)") }
        let size = Int(header.u32(16))
        guard size <= 16 << 20 else { throw V380Error.badResponse("iCSee packet too large (\(size))") }
        var body = [UInt8](repeating: 0, count: size)
        if size > 0 { try socket.readExact(into: &body, offset: 0, count: size, timeout: timeout) }
        return Packet(message: header.u16(14), body: body)
    }

    static func parseJSON(_ body: [UInt8]) -> [String: Any]? {
        // Trailing "\n\0", and some firmware pads with more zeros or slips in control characters.
        let cleaned = body.filter { $0 >= 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }
        let text = String(decoding: cleaned, as: UTF8.self)
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) as? [String: Any]
    }

    /// Sends a command and waits for its JSON reply, skipping any media or unrelated packets.
    func request(_ message: UInt16, _ json: [String: Any], timeout: TimeInterval = 8) throws -> [String: Any] {
        try send(message, json)
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { throw SocketError.timeout }
            let p = try readPacket(timeout: left)
            // Replies usually carry the request's id + 1, but not on every firmware; only skip the
            // keep-alive replies (1007) that can slip in between.
            guard p.isJSON, message == XMMessage.keepAlive || p.message != XMMessage.keepAlive &+ 1 else { continue }
            guard let reply = Self.parseJSON(p.body) else {
                throw V380Error.badResponse("unreadable reply to \(message)")
            }
            return reply
        }
    }

    func requestCommand(_ message: UInt16, _ name: String, _ body: Any? = nil, timeout: TimeInterval = 8) throws -> [String: Any] {
        var json: [String: Any] = ["Name": name, "SessionID": sessionHex]
        if let body { json[name] = body }
        return try request(message, json, timeout: timeout)
    }

    static func ret(_ reply: [String: Any]) -> Int { (reply["Ret"] as? NSNumber)?.intValue ?? -1 }
    /// 100 = OK; 515 = OK, upgrade available.
    static func isOK(_ reply: [String: Any]) -> Bool { [100, 515].contains(ret(reply)) }

    // MARK: Login & keep-alive

    func login(username: String, password: String) throws {
        let reply = try request(XMMessage.login, [
            "EncryptType": "MD5",
            "LoginType": "DVRIP-Web",
            "PassWord": Self.sofiaHash(password),
            "UserName": username,
        ])
        let code = Self.ret(reply)
        log("[icsee] login ret=\(code)")
        switch code {
        case 100, 515: break
        case 203: throw V380Error.wrongPassword
        case 113, 204: throw V380Error.wrongUsername
        case 205 where password.isEmpty && socket is XMCloudStream:
            // Over the cloud the firmware answers an empty password with 205 rather than accepting it.
            throw V380Error.badResponse("the camera refuses remote logins without a password. Set one in Settings (clear the password field and Save)")
        case 205, 206, 207:
            throw V380Error.badResponse("camera has locked this Mac out after too many wrong passwords — wait a few minutes or reboot the camera")
        default: throw V380Error.loginFailed(UInt32(truncatingIfNeeded: code))
        }
        if let id = reply["SessionID"] as? String {
            session = UInt32(id.lowercased().replacingOccurrences(of: "0x", with: ""), radix: 16) ?? 0
        }
        if let alive = (reply["AliveInterval"] as? NSNumber)?.doubleValue, alive > 0 { aliveInterval = alive }
        lastKeepAlive = Date()
    }

    /// The camera drops sessions that stay quiet; replies are skipped by whoever reads the socket.
    func keepAliveIfDue() throws {
        guard Date().timeIntervalSince(lastKeepAlive) >= max(5, aliveInterval * 0.6) else { return }
        lastKeepAlive = Date()
        try command(XMMessage.keepAlive, "KeepAlive")
    }

    /// The XM password hash: MD5, then each byte pair folded into one of 62 characters (8 chars total).
    static func sofiaHash(_ password: String) -> String {
        let chars = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        let md5 = Array(Insecure.MD5.hash(data: Data(password.utf8)))
        return String(stride(from: 0, to: md5.count, by: 2).map { chars[(Int(md5[$0]) + Int(md5[$0 + 1])) % 62] })
    }

    func shutdown() { socket.shutdown() }

    func close() {
        // Over UDP nothing tells the camera a session is over (no TCP FIN), and it stops taking new cloud
        // connections once a few stale ones pile up, so log out explicitly and let that get delivered.
        if let cloud = socket as? XMCloudStream {
            if session != 0 { try? send(XMMessage.logout, ["Name": "", "SessionID": sessionHex]) }
            cloud.drain(timeout: 0.6)
        }
        socket.close()
    }
}

/// Splits the media byte stream into frames.
/// - 00 00 01 FC: I-frame. media(u8: low nibble 2 = H.264, 3 = H.265) fps(u8) width/8 height/8 datetime(u32) length(u32)
/// - 00 00 01 FD: P-frame. length(u32)
/// - 00 00 01 FA: audio. codec(u8: 14 = G.711 A-law, 10 = µ-law) rate(u8) length(u16)
/// - 00 00 01 F9: info (skipped). type(u8) ?(u8) length(u16)
/// - 00 00 01 FE: picture; same header as FC.
struct XMFrameParser {
    private var buffer: [UInt8] = []
    private var offset = 0
    private var fps = 25
    private var lastVideoMs: UInt64 = 0
    private var haveClock = false

    mutating func append(_ bytes: [UInt8]) {
        if offset > 0 && offset >= buffer.count / 2 { buffer.removeFirst(offset); offset = 0 }
        buffer.append(contentsOf: bytes)
    }

    /// The next complete frame, or nil when more bytes are needed.
    mutating func next() -> MediaFrame? {
        while true {
            let avail = buffer.count - offset
            guard avail >= 8 else { return nil }
            let o = offset
            guard buffer[o] == 0, buffer[o + 1] == 0, buffer[o + 2] == 1, (0xF9...0xFE).contains(buffer[o + 3]) else {
                resync(); continue
            }
            let type = buffer[o + 3]
            let headerSize: Int, length: Int
            switch type {
            case 0xFC, 0xFE:
                guard avail >= 16 else { return nil }
                headerSize = 16; length = Int(buffer.u32(o + 12))
            case 0xFD:
                headerSize = 8; length = Int(buffer.u32(o + 4))
            case 0xFA, 0xF9:
                headerSize = 8; length = Int(buffer.u16(o + 6))
            default:
                resync(); continue
            }
            guard length <= 8 << 20 else { offset += 4; resync(); continue }
            guard avail >= headerSize + length else { return nil }
            let payload = Array(buffer[(o + headerSize)..<(o + headerSize + length)])
            offset += headerSize + length

            switch type {
            case 0xFC, 0xFE:
                let codec = buffer[o + 4] & 0x0F
                guard codec == 2 || codec == 3 else { continue } // JPEG snapshots and the like
                if buffer[o + 5] > 0 { fps = Int(buffer[o + 5]) }
                let wall = UInt64(Self.wallClock(buffer.u32(o + 8))) * 1000
                let expected = lastVideoMs + UInt64(1000 / fps)
                // Keyframes carry the camera's clock (whole seconds); between them, count frames.
                let ts = (!haveClock || abs(Int64(wall) - Int64(expected)) > 1500) ? wall : expected
                haveClock = true
                lastVideoMs = ts
                return MediaFrame(kind: .video, isKeyFrame: true, timestamp: ts, frameRate: UInt16(fps), payload: payload)
            case 0xFD:
                guard haveClock else { continue } // nothing decodes before the first keyframe anyway
                lastVideoMs += UInt64(1000 / fps)
                return MediaFrame(kind: .video, isKeyFrame: false, timestamp: lastVideoMs, frameRate: UInt16(fps), payload: payload)
            case 0xFA:
                let codec: AudioCodec
                switch buffer[o + 4] {
                case 14: codec = .alaw
                case 10: codec = .mulaw
                default: codec = .unsupported(UInt16(buffer[o + 4]))
                }
                return MediaFrame(kind: .audio, audioCodec: codec, isKeyFrame: false, timestamp: lastVideoMs, frameRate: 0, payload: payload)
            default:
                continue
            }
        }
    }

    /// Skips to the next frame marker. 00 00 01 F9…FE never occurs inside H.264/H.265 (the NAL forbidden bit).
    private mutating func resync() {
        var i = offset + 1
        while i + 3 < buffer.count {
            if buffer[i] == 0, buffer[i + 1] == 0, buffer[i + 2] == 1, (0xF9...0xFE).contains(buffer[i + 3]) { break }
            i += 1
        }
        offset = min(i, max(offset, buffer.count - 3))
    }

    /// Packed camera wall-clock → seconds since 1970, keeping the local time as if it were UTC (like V380).
    static func wallClock(_ v: UInt32) -> Int {
        var t = tm()
        t.tm_sec = Int32(v & 0x3F)
        t.tm_min = Int32((v >> 6) & 0x3F)
        t.tm_hour = Int32((v >> 12) & 0x1F)
        t.tm_mday = Int32((v >> 17) & 0x1F)
        t.tm_mon = Int32((v >> 22) & 0x0F) - 1
        t.tm_year = Int32(v >> 26) + 100
        return timegm(&t)
    }
}

/// An iCSee / XMEye camera on the local network.
public final class XMSession: CameraSession {
    public let config: CameraConfig
    public var log: (String) -> Void = { _ in }

    private let lock = NSLock()
    private var cancelled = false
    private var connection: XMConnection?
    private var parser = XMFrameParser()
    private var lastPTZ = "DirectionUp"
    private var playbackFrom: UInt32 = 0
    private var playbackSegment: RecordingSegment?
    private var currentRoute: ConnectionRoute?
    /// The white-light setting read before live started, so light changes can ride the live connection.
    private var whiteLight: Any?
    /// Testing: use only this route instead of LAN first, then the cloud.
    public var forcedRoute: ConnectionRoute?
    private static let controlQueue = DispatchQueue(label: "openv380.icsee.control")

    public init(config: CameraConfig) {
        self.config = config
    }

    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    /// How the session reached the camera (nil until connected).
    public var route: ConnectionRoute? { lock.lock(); defer { lock.unlock() }; return currentRoute }

    /// A fresh, logged-in connection (each job and each side channel gets its own). With remote access on, the
    /// iCSee cloud (by serial number) first and the LAN as fallback; otherwise the LAN only.
    private func connect() throws -> XMConnection {
        let host = config.host.trimmingCharacters(in: .whitespaces)
        let remote = config.remote && !config.serial.isEmpty
        var routes: [ConnectionRoute] = []
        if let forcedRoute { routes = [forcedRoute] } else {
            if remote { routes.append(.remote) }
            if !host.isEmpty { routes.append(.local) }
        }
        guard !routes.isEmpty else { throw V380Error.badResponse("no IP address set for this camera") }
        var lastError: Error = SocketError.closed
        var offline: V380Error?, localCredentialError = false
        for route in routes {
            if isCancelled { throw SocketError.closed }
            do {
                let c: XMConnection
                switch route {
                case .local:
                    c = try XMConnection(host: host, port: config.port)
                case .remote:
                    c = XMConnection(stream: try XMCloudStream.open(serial: config.serial, log: log,
                                                                    shouldStop: { [weak self] in self?.isCancelled ?? true }))
                }
                c.log = log
                do {
                    try c.login(username: config.username, password: config.password)
                    // An IP address can pass to another camera (DHCP, a swapped camera): don't show that one.
                    if route == .local && !config.serial.isEmpty {
                        let info = try c.requestCommand(XMMessage.systemInfo, "SystemInfo")["SystemInfo"] as? [String: Any]
                        if let found = info?["SerialNo"] as? String, !found.isEmpty,
                           found.caseInsensitiveCompare(config.serial) != .orderedSame {
                            throw V380Error.badResponse("a different camera is at \(host) now (its serial doesn't match)")
                        }
                    }
                } catch {
                    c.close()
                    throw error
                }
                lock.lock(); currentRoute = route; lock.unlock()
                return c
            } catch {
                log("[icsee] \(route == .local ? "LAN" : "cloud") connection failed: \(error)")
                lastError = error
                if case V380Error.offline = error { offline = error as? V380Error }
                if route == .local, let e = error as? V380Error, e.isCredentialError { localCredentialError = true }
            }
        }
        // The cloud's "offline" is the real story: a wrong password at the old address most likely means another
        // camera has that address now (and a credential error would stop the app from retrying).
        if let offline {
            if localCredentialError && !config.serial.isEmpty {
                throw V380Error.offline("camera is offline (the iCSee cloud can't reach it). The camera at \(host) didn't accept this password, so it's probably a different camera")
            }
            throw offline
        }
        throw lastError
    }

    /// LAN only: checks the login (throws `V380Error.wrongPassword` when the camera rejects it).
    public static func verifyLogin(_ config: CameraConfig) throws {
        let c = try XMConnection(host: config.host.trimmingCharacters(in: .whitespaces), port: config.port)
        defer { c.close() }
        try c.login(username: config.username, password: config.password)
    }

    /// LAN only: logs in and reads the camera's cloud serial number (needed for remote access).
    public static func fetchSerial(_ config: CameraConfig) throws -> String {
        let c = try XMConnection(host: config.host.trimmingCharacters(in: .whitespaces), port: config.port)
        defer { c.close() }
        try c.login(username: config.username, password: config.password)
        let reply = try c.requestCommand(XMMessage.systemInfo, "SystemInfo")
        guard let info = reply["SystemInfo"] as? [String: Any], let serial = info["SerialNo"] as? String, !serial.isEmpty else {
            throw V380Error.badResponse("camera didn't report a serial number (ret \(XMConnection.ret(reply)))")
        }
        return serial
    }

    /// LAN only: changes the login's password on the camera (the iCSee app then asks for it once).
    public static func changePassword(_ config: CameraConfig, to newPassword: String) throws {
        let c = try XMConnection(host: config.host.trimmingCharacters(in: .whitespaces), port: config.port)
        defer { c.close() }
        try c.login(username: config.username, password: config.password)
        let reply = try c.request(XMMessage.changePassword, [
            "EncryptType": "MD5", "UserName": config.username, "SessionID": c.sessionHex,
            "PassWord": XMConnection.sofiaHash(config.password), "NewPassWord": XMConnection.sofiaHash(newPassword),
        ])
        guard XMConnection.isOK(reply) else {
            throw V380Error.badResponse("camera refused the new password (ret \(XMConnection.ret(reply)))")
        }
    }

    private func requireConnection() throws -> XMConnection {
        lock.lock(); defer { lock.unlock() }
        guard let c = connection else { throw SocketError.closed }
        return c
    }

    public func authenticateAnywhere(shouldStop: () -> Bool) throws {
        if shouldStop() { throw SocketError.closed }
        let c = try connect()
        lock.lock(); connection = c; let wasCancelled = cancelled; lock.unlock()
        if wasCancelled { c.shutdown() }
        log(route == .remote ? "[icsee] logged in through the iCSee cloud" : "[icsee] logged in to \(config.host):\(config.port)")
    }

    public func cancel() {
        lock.lock(); cancelled = true; let c = connection; lock.unlock()
        c?.shutdown()
    }

    public func close() {
        lock.lock(); let c = connection; connection = nil; lock.unlock()
        c?.close()
    }

    // MARK: - Live

    public func startLive() throws -> StreamInfo {
        let c = try requireConnection()
        // Read the light setting now: once video flows, replies on this connection are skipped, and a side
        // connection costs a whole new login (about 10 s and one of the camera's few cloud slots when remote).
        if let reply = try? c.requestCommand(XMMessage.getConfig, "Camera.WhiteLight"), XMConnection.isOK(reply) {
            lock.lock(); whiteLight = reply["Camera.WhiteLight"]; lock.unlock()
        }
        // The cloud relay manages about 1 Mbit/s (≈8 fps of the main stream), so remote viewing uses the sub stream.
        let main = config.hd && route != .remote
        let params: [String: Any] = ["Channel": 0, "CombinMode": "NONE",
                                     "StreamType": main ? "Main" : "Extra1", "TransMode": "TCP"]
        let reply = try c.requestCommand(XMMessage.monitorClaim, "OPMonitor", ["Action": "Claim", "Parameter": params])
        let ret = XMConnection.ret(reply)
        // Over the cloud the claim can answer 122 and the stream still starts.
        guard XMConnection.isOK(reply) || ret == 122 else { throw V380Error.streamRefused(Int32(ret)) }
        if ret == 122 { log("[icsee] monitor claim ret=122, starting anyway") }
        try c.command(XMMessage.monitorStart, "OPMonitor", ["Action": "Start", "Parameter": params])
        parser = XMFrameParser()
        log("[icsee] live started (\(main ? "main" : "sub") stream)")
        // The real frame size is taken from the H.26x stream, as with V380.
        return StreamInfo(width: 1280, height: 720, deviceVersion: 0, communicationVersion: 0)
    }

    public func receiveFrames(_ onFrame: (MediaFrame) -> Void) throws {
        let c = try requireConnection()
        while !isCancelled {
            try c.keepAliveIfDue()
            let p = try c.readPacket(timeout: 10)
            if p.isJSON { continue } // keep-alive / control replies
            parser.append(p.body)
            while let frame = parser.next() { onFrame(frame) }
        }
        throw SocketError.closed
    }

    // MARK: - Controls

    public func ptzMove(_ direction: PTZDirection) {
        let name: String
        switch direction {
        case .left: name = "DirectionLeft"
        case .right: name = "DirectionRight"
        case .up: name = "DirectionUp"
        case .down: name = "DirectionDown"
        }
        lock.lock(); lastPTZ = name; lock.unlock()
        sendPTZ(name, preset: 65535) // 65535 = start moving
    }

    public func ptzStop() {
        lock.lock(); let name = lastPTZ; lock.unlock()
        sendPTZ(name, preset: -1) // the same command with -1 stops it
    }

    private func sendPTZ(_ name: String, preset: Int) {
        lock.lock(); let c = connection; lock.unlock()
        guard let c else { return }
        let parameter: [String: Any] = [
            "AUX": ["Number": 0, "Status": "On"], "Channel": 0, "MenuOpts": "Enter",
            "POINT": ["bottom": 0, "left": 0, "right": 0, "top": 0],
            "Pattern": "SetBegin", "Preset": preset, "Step": 5, "Tour": 0,
        ]
        Self.controlQueue.async {
            // The live reader skips the reply.
            do { try c.command(XMMessage.ptz, "OPPTZControl", ["Command": name, "Parameter": parameter]) }
            catch { self.log("[icsee] ptz failed: \(error)") }
        }
    }

    /// Sets the white light's work mode: on the live connection when its setting was read at start (the reply is
    /// skipped by the live reader), otherwise on a side connection.
    public func setLight(_ mode: CameraLight) {
        let workMode: String
        switch mode {
        case .on: workMode = "KeepOpen"
        case .off: workMode = "Close"
        case .auto: workMode = "Auto"
        }
        lock.lock(); let live = connection; let cached = whiteLight; lock.unlock()
        if let live, let cached {
            let updated = Self.withWorkMode(cached, workMode)
            lock.lock(); whiteLight = updated; lock.unlock()
            Self.controlQueue.async { [self] in
                do { try live.command(XMMessage.setConfig, "Camera.WhiteLight", updated); log("[icsee] light \(workMode) sent") }
                catch { log("[icsee] light failed: \(error)") }
            }
            return
        }
        Self.controlQueue.async { [self] in
            do {
                let c = try connect()
                defer { c.close() }
                let name = "Camera.WhiteLight"
                let current = try c.requestCommand(XMMessage.getConfig, name)
                guard XMConnection.isOK(current) else {
                    log("[icsee] camera has no white light setting (ret \(XMConnection.ret(current)))"); return
                }
                let updated = Self.withWorkMode(current[name] as Any, workMode)
                let reply = try c.requestCommand(XMMessage.setConfig, name, updated)
                log("[icsee] light \(workMode) ret=\(XMConnection.ret(reply))")
            } catch {
                log("[icsee] light failed: \(error)")
            }
        }
    }

    /// The light setting with a new WorkMode (some firmware wraps it in a one-element array).
    private static func withWorkMode(_ setting: Any, _ workMode: String) -> Any {
        if var list = setting as? [[String: Any]], !list.isEmpty {
            list[0]["WorkMode"] = workMode; return list
        }
        var dict = setting as? [String: Any] ?? [:]
        dict["WorkMode"] = workMode
        return dict
    }

    // MARK: - Talk

    public func openTalk() throws -> TalkChannel {
        let c = try connect()
        do {
            let body: [String: Any] = ["Action": "Claim", "AudioFormat": ["EncodeType": "G711_ALAW"]]
            let reply = try c.requestCommand(XMMessage.talkClaim, "OPTalk", body)
            log("[icsee] talk claim ret=\(XMConnection.ret(reply))")
            guard XMConnection.isOK(reply) else {
                throw V380Error.badResponse("camera refused talk (\(XMConnection.ret(reply)))")
            }
            try c.command(XMMessage.talkStart, "OPTalk", ["Action": "Start", "AudioFormat": ["EncodeType": "G711_ALAW"]])
            c.socket.setSendTimeout(2)
            return XMTalkChannel(connection: c)
        } catch {
            c.close()
            throw error
        }
    }

    // MARK: - Recordings

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC") // camera local time, kept as if UTC
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    static func cameraTime(_ s: String) -> UInt32? {
        timeFormatter.date(from: s).map { UInt32(clamping: Int($0.timeIntervalSince1970)) }
    }

    static func cameraTimeString(_ seconds: UInt32) -> String {
        timeFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    /// Recording type from the file name, e.g. /idea0/2024-05-01/001/10.00.00-10.05.00[M][@1a2][0].h264
    static func kind(fromFileName name: String) -> RecordingSegment.Kind {
        if name.contains("[M]") { return .motion }
        if name.contains("[A]") { return .alarm }
        return .normal
    }

    public func listRecordings(year: Int, month: Int, day: Int) throws -> [RecordingSegment] {
        let c = try requireConnection()
        let dayString = String(format: "%04d-%02d-%02d", year, month, day)
        let end = "\(dayString) 23:59:59"
        var begin = "\(dayString) 00:00:00"
        var byStart: [UInt32: RecordingSegment] = [:]

        // The camera answers at most 64 files per query; continue from the last one until a short page.
        for _ in 0..<60 where !isCancelled {
            let query: [String: Any] = [
                "BeginTime": begin, "EndTime": end, "Channel": 0, "DriverTypeMask": "0x0000FFFF",
                "Event": "*", "StreamType": "0x00000000", "Type": "h264",
            ]
            let reply = try c.requestCommand(XMMessage.fileQuery, "OPFileQuery", query, timeout: 15)
            let code = XMConnection.ret(reply)
            guard code == 100 else {
                log("[icsee] file query ret=\(code)") // 119 = no files
                break
            }
            let files = reply["OPFileQuery"] as? [[String: Any]] ?? []
            var lastBegin: String?
            for f in files {
                guard let name = f["FileName"] as? String, let b = f["BeginTime"] as? String,
                      let start = Self.cameraTime(b),
                      let stop = (f["EndTime"] as? String).flatMap(Self.cameraTime) else { continue }
                lastBegin = b
                byStart[start] = RecordingSegment(id: start, rawType: Self.kind(fromFileName: name).rawValue,
                                                  start: start, end: max(stop, start + 1), fileName: name)
            }
            guard files.count >= 64, let next = lastBegin, next != begin else { break }
            begin = next
        }
        let list = byStart.values.sorted { $0.start < $1.start }
        log("[icsee] \(list.count) recordings on \(dayString)")
        return list
    }

    private func playbackParameter(_ name: String) -> [String: Any] {
        ["PlayMode": "ByName", "FileName": name, "StreamType": 0, "Value": 0, "TransMode": "TCP", "Channel": 0]
    }

    public func startPlayback(_ segment: RecordingSegment, from time: UInt32) throws -> PlaybackInfo {
        let c = try requireConnection()
        guard let name = segment.fileName else { throw V380Error.badResponse("recording has no file name") }
        let from = min(max(time, segment.start), segment.end)
        let body: (String) -> [String: Any] = { action in
            ["Action": action, "Parameter": self.playbackParameter(name),
             "StartTime": Self.cameraTimeString(from), "EndTime": Self.cameraTimeString(segment.end)]
        }
        let reply = try c.requestCommand(XMMessage.playbackClaim, "OPPlayBack", body("Claim"))
        guard XMConnection.isOK(reply) else {
            throw V380Error.badResponse("camera refused playback (\(XMConnection.ret(reply)))")
        }
        // "DownloadStart" sends as fast as the network allows, which the 16×/32× scan and exports need;
        // the player paces frames itself. Frames before `from` are skipped in `receivePlayback`.
        try c.command(XMMessage.playback, "OPPlayBack", body("DownloadStart"))
        parser = XMFrameParser()
        playbackFrom = from
        playbackSegment = segment
        log("[icsee] playback \(name) from \(Self.cameraTimeString(from))")
        return PlaybackInfo(width: 0, height: 0)
    }

    public func receivePlayback(_ onFrame: (MediaFrame) -> Void) throws {
        let c = try requireConnection()
        var started = false, loggedFirst = false
        var delivered = 0
        while !isCancelled {
            try c.keepAliveIfDue()
            let p: XMConnection.Packet
            do {
                p = try c.readPacket(timeout: 12)
            } catch SocketError.closed where delivered > 0 {
                return // some firmware simply hangs up at the end of the file
            }
            if p.isJSON { continue }
            if p.body.isEmpty { log("[icsee] playback finished"); return } // an empty packet marks the end
            parser.append(p.body)
            while let frame = parser.next() {
                if delivered == 0, !loggedFirst, frame.kind == .video {
                    loggedFirst = true // shows whether the firmware honoured StartTime or sent the file from its start
                    log("[icsee] camera sent first frame at \(Self.cameraTimeString(UInt32(clamping: frame.timestamp / 1000)))")
                }
                if !started {
                    // Start at the first keyframe at (or just before) the requested time.
                    guard frame.kind == .video, frame.isKeyFrame, frame.timestamp / 1000 + 2 >= UInt64(playbackFrom) else { continue }
                    started = true
                    log("[icsee] first played frame at \(Self.cameraTimeString(UInt32(clamping: frame.timestamp / 1000)))")
                }
                delivered += 1
                onFrame(frame)
            }
        }
    }

    public func stopPlayback() {
        lock.lock(); let c = connection; connection = nil; let segment = playbackSegment; lock.unlock()
        guard let c else { return }
        if let name = segment?.fileName {
            try? c.command(XMMessage.playback, "OPPlayBack", [
                "Action": "DownloadStop", "Parameter": playbackParameter(name),
                "StartTime": Self.cameraTimeString(playbackFrom), "EndTime": Self.cameraTimeString(segment!.end),
            ])
        }
        c.close()
    }
}

/// Talk on its own connection: G.711 A-law in 320-byte audio frames (40 ms at 8 kHz).
final class XMTalkChannel: TalkChannel {
    let samplesPerBlock = 320
    private let connection: XMConnection
    private let lock = NSLock()
    private var closed = false

    init(connection: XMConnection) { self.connection = connection }

    func send(_ samples: [Int16]) throws {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { throw SocketError.closed }
        try connection.keepAliveIfDue()
        // The camera echoes status and audio back on this socket; drain it so its buffers don't fill.
        while (try? connection.socket.waitReadable(0)) == true,
              let some = try? connection.socket.readSome(max: 8192, timeout: 0), !some.isEmpty {}

        let audio = ALawEncoder.encode(samples)
        var frame = [UInt8](repeating: 0, count: 8)
        frame[2] = 1; frame[3] = 0xFA
        frame[4] = 14 // G.711 A-law
        frame[5] = 2  // 8 kHz
        frame.putU16(UInt16(audio.count), at: 6)
        try connection.sendRaw(XMMessage.talkData, frame + audio)
    }

    func close() {
        lock.lock(); let wasClosed = closed; closed = true; lock.unlock()
        guard !wasClosed else { return }
        try? connection.command(XMMessage.talkStart, "OPTalk", ["Action": "Stop", "AudioFormat": ["EncodeType": "G711_ALAW"]])
        connection.shutdown()
        connection.close()
    }
}

/// 16-bit PCM → G.711 A-law (ITU-T G.711).
enum ALawEncoder {
    static func encode(_ samples: [Int16]) -> [UInt8] { samples.map(encode) }

    static func encode(_ sample: Int16) -> UInt8 {
        var pcm = Int(sample) >> 3 // 13-bit
        let mask: Int
        if pcm >= 0 { mask = 0xD5 } else { mask = 0x55; pcm = -pcm - 1 }
        let segmentEnds = [0x1F, 0x3F, 0x7F, 0xFF, 0x1FF, 0x3FF, 0x7FF, 0xFFF]
        guard let seg = segmentEnds.firstIndex(where: { pcm <= $0 }) else { return UInt8(0x7F ^ mask) }
        var aval = seg << 4
        aval |= seg < 2 ? (pcm >> 1) & 0x0F : (pcm >> seg) & 0x0F
        return UInt8((aval ^ mask) & 0xFF)
    }
}
