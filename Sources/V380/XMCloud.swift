import Darwin
import Foundation

/// The byte stream DVRIP runs over: a TCP socket on the LAN, or an XMCloud stream over the internet.
protocol XMByteStream: AnyObject {
    func write(_ data: [UInt8]) throws
    /// Reads exactly `count` bytes into `buf` at `offset`; each wait for more data is bounded by `timeout`.
    func readExact(into buf: inout [UInt8], offset: Int, count: Int, timeout: TimeInterval) throws
    func readSome(max: Int, timeout: TimeInterval) throws -> [UInt8]
    /// True when data is waiting (or the stream has ended, so a read won't block).
    func waitReadable(_ timeout: TimeInterval) throws -> Bool
    func setSendTimeout(_ timeout: TimeInterval)
    /// Unblocks pending reads and writes; safe from any thread.
    func shutdown()
    func close()
}

extension TCPSocket: XMByteStream {}

/// Reaches an iCSee camera from anywhere by its cloud serial number, the way the iCSee app does when away
/// from home (Xiongmai's "XMCloud" NAT service, all UDP):
///
/// 1. `secu100.net:7999` names the current master server; the master (port 8777) says which NAT server
///    the camera is registered with and whether it is online.
/// 2. The NAT server tells us our public address, and forwards a PeerConnect to the camera, which answers
///    with its own addresses and a proxy (relay) server.
/// 3. Hello packets punch a direct UDP path; if that fails (always from inside the camera's own network,
///    and behind strict NATs) both sides meet at the proxy instead.
/// 4. "XMIP" (sequence numbers, ACKs, retransmits) turns the UDP path into a reliable byte stream, and
///    ordinary DVRIP runs on top, exactly as over TCP on the LAN.
///
/// Worked out from github.com/ramazansancar/xmeye-wrapper (core-go/cloud) and verified against a
/// real camera. The camera only accepts cloud logins once its admin password is not empty (Ret 205).
final class XMCloudStream: XMByteStream {
    private enum Cmd {
        static let masterReq: UInt32 = 0x05F4_2014, masterRsp: UInt32 = 0x05F5_2014
        static let natServerReq: UInt32 = 0xB000_2015, natServerRsp: UInt32 = 0xB001_2015
        static let wanAddrReq: UInt32 = 0x03E8_2012, wanAddrRsp: UInt32 = 0x03E9_2012
        static let peerConnect: UInt32 = 0x03EC_2012, peerConnectAck: UInt32 = 0x03ED_2012
        static let helloReq: UInt32 = 0x07D0_2012, helloRsp: UInt32 = 0x07D1_2012
        static let heartbeat: UInt32 = 0x07D2_2012, data: UInt32 = 0x07D3_2012
        static let close: UInt32 = 0x07D4_2012, closeEx: UInt32 = 0x07D6_2014
        static let proxyReq: UInt32 = 0x0BB9_2012, proxyRsp: UInt32 = 0x0BBA_2012, proxyFull: UInt32 = 0x0BBA_2013
    }
    private static let masterHosts = ["secu100.net", "112.124.0.188", "54.84.132.236"]
    private static let sliceSize = 1388           // 1400-byte MTU minus the XMIP header
    private static let sendWindow = 128           // unacknowledged slices in flight
    private static let retransmitAfter = 0.3
    private static let giveUpAfter = 8.0          // a slice nobody acknowledges for this long ends the stream
    private static let silenceLimit = 45.0        // nothing at all from the peer for this long ends the stream

    private let udp: UDPSocket
    private let peer: sockaddr_in
    private let mySession: UInt32
    private let myUUID: String
    let viaProxy: Bool
    var log: (String) -> Void

    private let cond = NSCondition()
    // Guarded by `cond`:
    private var inbox: [UInt8] = []
    private var inboxOffset = 0
    private var nextRecvSeq: UInt32 = 0
    private var reorder: [UInt32: [UInt8]] = [:]
    private var sendSeq: UInt32 = 0
    private var unacked: [UInt32: (packet: [UInt8], sent: Date, first: Date)] = [:]
    private var ended: SocketError?
    private var sendTimeout: TimeInterval = 10

    private init(udp: UDPSocket, peer: sockaddr_in, mySession: UInt32, myUUID: String, viaProxy: Bool,
                 log: @escaping (String) -> Void) {
        self.udp = udp; self.peer = peer; self.mySession = mySession; self.myUUID = myUUID
        self.viaProxy = viaProxy; self.log = log
        let thread = Thread { [self] in receiveLoop() }
        thread.name = "camview.xmcloud"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    // MARK: - Connecting

    /// Finds the camera by serial and opens a stream to it. Takes 1–15 s; `shouldStop` aborts between steps.
    static func open(serial: String, log: @escaping (String) -> Void, shouldStop: () -> Bool) throws -> XMCloudStream {
        let serial = serial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !serial.isEmpty else { throw V380Error.badResponse("no cloud serial number saved for this camera") }
        let udp = try UDPSocket()
        let t0 = Date()
        func elapsed() -> String { String(format: "%.1fs", Date().timeIntervalSince(t0)) }
        var keep = false
        defer { if !keep { udp.close() } }
        func stop() throws { if shouldStop() { throw SocketError.closed } }

        // 1. Master server, then the camera's NAT server.
        var candidates: [String] = []
        for host in masterHosts { for ip in UDPSocket.resolve(host) where !candidates.contains(ip) { candidates.append(ip) } }
        guard !candidates.isEmpty else { throw SocketError.connectFailed("can't resolve the iCSee cloud (no internet?)") }
        var natServer: sockaddr_in?
        var masterAnswered = false
        lookup: for round in 0..<2 {
            for ip in candidates {
                try stop()
                var master = ip
                var discovery = [UInt8](repeating: 0, count: 104)
                discovery.putU32(Cmd.masterReq, at: 0)
                discovery.putASCII("1234567890ab", at: 4, size: 100)
                if let reply = udp.request(discovery, to: UDPSocket.address(ip, 7999), timeout: 1.5, expect: Cmd.masterRsp),
                   reply.count >= 24 {
                    masterAnswered = true
                    let named = reply.ascii(4, 20)
                    if !named.isEmpty { master = named }
                }
                let query = Array(Cmd.natServerReq.littleEndianBytes) + Array(serial.utf8)
                for _ in 0..<2 {
                    guard let reply = udp.request(query, to: UDPSocket.address(master, 8777), timeout: 1.5,
                                                  expect: Cmd.natServerRsp), reply.count >= 140 else { continue }
                    let status = Int32(bitPattern: reply.u32(4))
                    guard status == 1 else {
                        throw V380Error.offline("camera is offline (the iCSee cloud can't reach it, status \(status))")
                    }
                    let port = reply.u32(128)
                    natServer = UDPSocket.address(reply.ascii(108, 20), UInt16(port == 0 ? 8765 : min(port, 65535)))
                    break lookup
                }
            }
            if round == 0 { log("[cloud] lookup got no answer, retrying") }
        }
        guard let natServer else {
            // The cloud is reachable but has nothing for this serial: seen for an unplugged camera.
            if masterAnswered { throw V380Error.offline("camera is offline (the iCSee cloud can't reach it)") }
            throw SocketError.connectFailed("the iCSee cloud didn't answer (no internet, or UDP blocked?)")
        }
        log("[cloud] camera is online (\(elapsed()))")

        // 2. Our public address, then PeerConnect.
        let mySession = UInt32.random(in: 0x1000...0xFFFF_FFF0)
        let myUUID = String(format: "!xmnatuuid-IEClient-%04d%04d%04d", Int(Date().timeIntervalSince1970 * 1000) % 10000,
                            Int.random(in: 0...9999), Int.random(in: 0...9999))
        var wanIP = "0.0.0.0", wanPort = udp.localPort
        for _ in 0..<3 {
            try stop()
            if let r = udp.request(Array(Cmd.wanAddrReq.littleEndianBytes), to: natServer, timeout: 1, expect: Cmd.wanAddrRsp),
               r.count >= 24 {
                wanIP = r.ascii(4, 16); wanPort = r.u16(20); break
            }
        }
        var connect = [UInt8](repeating: 0, count: 360)
        connect.putU32(Cmd.peerConnect, at: 0)
        connect.putU32(mySession, at: 4)
        connect.putASCII(myUUID, at: 8, size: 100)
        connect.putASCII(serial, at: 108, size: 100)
        connect.putASCII(wanIP, at: 208, size: 16)
        connect.putU16(wanPort, at: 224)
        connect.putU16(udp.localPort, at: 326)
        connect.putU32(UInt32(Date().timeIntervalSince1970), at: 352)

        struct Reverse { var dstSession: UInt32; var targets: [sockaddr_in]; var proxy: sockaddr_in? }
        var reverse: Reverse?
        var peer: sockaddr_in?
        // The camera answers through its NAT server, usually in 1–4 s but sometimes much later.
        udp.send(connect, to: natServer)
        let connectDeadline = Date().addingTimeInterval(15)
        var lastSent = Date()
        while reverse == nil && peer == nil {
            try stop()
            guard Date() < connectDeadline else {
                // Seen when several recent remote sessions are still open on the camera (they linger ~35 s).
                throw SocketError.connectFailed("the camera didn't answer through the iCSee cloud. It may be busy with other remote connections; try again in a minute")
            }
            if Date().timeIntervalSince(lastSent) >= 1 { udp.send(connect, to: natServer); lastSent = Date() }
            guard let (b, from) = udp.receive(timeout: 0.3) else { continue }
            switch b.count >= 4 ? b.u32(0) : 0 {
            case Cmd.peerConnectAck where b.count >= 12:
                let status = Int32(bitPattern: b.u32(8))
                if status != 1 { throw SocketError.connectFailed("the iCSee cloud refused the connection (status \(status))") }
            case Cmd.peerConnect where b.count >= 360 && b.u32(328) == mySession:
                var targets: [sockaddr_in] = []
                let lanPort = b.u16(326)
                if lanPort > 0 {
                    for ip in b.ascii(226, 100).split(whereSeparator: { ",; ".contains($0) }) {
                        targets.append(UDPSocket.address(String(ip), lanPort))
                    }
                }
                let wanPort = b.u16(224), wan = b.ascii(208, 16)
                if wanPort > 0, !wan.isEmpty { targets.append(UDPSocket.address(wan, wanPort)) }
                let proxyPort = b.u32(348), proxyIP = b.ascii(332, 16)
                reverse = Reverse(dstSession: b.u32(4), targets: targets,
                                  proxy: proxyPort > 0 && !proxyIP.isEmpty ? UDPSocket.address(proxyIP, UInt16(min(proxyPort, 65535))) : nil)
            case Cmd.helloReq where b.count >= 112:
                udp.send(helloRsp(mySession, myUUID, b), to: from)
                peer = from
            default: break
            }
        }

        log("[cloud] camera answered: \(reverse?.targets.count ?? 0) direct address(es), relay \(reverse?.proxy != nil ? "offered" : "none") (\(elapsed()))")
        // 3. Direct P2P and the proxy together; direct gets a 1 s head start since it's faster when it works.
        var viaProxy = false
        if peer == nil, let reverse {
            var register: [UInt8]?
            if reverse.proxy != nil {
                var r = [UInt8](repeating: 0, count: 212)
                r.putU32(Cmd.proxyReq, at: 0)
                r.putASCII(myUUID, at: 4, size: 100)
                r.putU32(mySession, at: 104)
                r.putASCII(serial, at: 108, size: 100)
                r.putU32(reverse.dstSession, at: 208)
                register = r
            }
            if let found = try handshake(udp, direct: reverse.targets, proxy: reverse.proxy, register: register,
                                         mySession, myUUID, shouldStop: shouldStop) {
                peer = found.peer; viaProxy = found.viaProxy
            }
        }
        guard let peer else { throw SocketError.connectFailed("couldn't reach the camera through the iCSee cloud") }
        log(viaProxy ? "[cloud] connected through the relay (\(elapsed()))" : "[cloud] connected directly, P2P (\(elapsed()))")
        keep = true
        return XMCloudStream(udp: udp, peer: peer, mySession: mySession, myUUID: myUUID, viaProxy: viaProxy, log: log)
    }

    /// Says hello to the camera's direct addresses and, after a second, registers with the proxy and says hello
    /// there too (the camera joins the proxy on its own). Returns whoever answers first.
    private static func handshake(_ udp: UDPSocket, direct: [sockaddr_in], proxy: sockaddr_in?, register: [UInt8]?,
                                  _ mySession: UInt32, _ myUUID: String,
                                  shouldStop: () -> Bool) throws -> (peer: sockaddr_in, viaProxy: Bool)? {
        let start = Date(), deadline = start.addingTimeInterval(12)
        var attempt: UInt32 = 0, lastHello = Date.distantPast, lastRegister = Date.distantPast
        func isProxy(_ a: sockaddr_in) -> Bool {
            guard let proxy else { return false }
            return a.sin_addr.s_addr == proxy.sin_addr.s_addr && a.sin_port == proxy.sin_port
        }
        while Date() < deadline {
            if shouldStop() { throw SocketError.closed }
            let now = Date()
            let useProxy = proxy != nil && (now.timeIntervalSince(start) >= 1 || direct.isEmpty)
            if useProxy, let proxy, let register, now.timeIntervalSince(lastRegister) >= 3 {
                udp.send(register, to: proxy); lastRegister = now
            }
            if now.timeIntervalSince(lastHello) >= 0.5 {
                var hello = [UInt8](repeating: 0, count: 112)
                hello.putU32(Cmd.helloReq, at: 0)
                hello.putU32(mySession, at: 4)
                hello.putASCII(myUUID, at: 8, size: 100)
                hello.putU32(attempt, at: 108)
                for t in direct { udp.send(hello, to: t) }
                if useProxy, let proxy { udp.send(hello, to: proxy) }
                attempt += 1; lastHello = now
            }
            guard let (b, from) = udp.receive(timeout: 0.2), b.count >= 4 else { continue }
            switch b.u32(0) {
            case Cmd.helloRsp, Cmd.heartbeat: return (from, isProxy(from))
            case Cmd.helloReq where b.count >= 112:
                udp.send(helloRsp(mySession, myUUID, b), to: from)
                return (from, isProxy(from))
            default: continue
            }
        }
        return nil
    }

    private static func helloRsp(_ mySession: UInt32, _ myUUID: String, _ request: [UInt8]) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: 112)
        p.putU32(Cmd.helloRsp, at: 0)
        p.putU32(mySession, at: 4)
        p.putASCII(myUUID, at: 8, size: 100)
        p[108] = request[108]; p[109] = request[109] // echo the peer's attempt number
        p.putU16(2, at: 110)
        return p
    }

    // MARK: - XMIP framing

    private static func xmip(seq: UInt32, flags: UInt8, count: UInt8 = 1, payload: ArraySlice<UInt8> = []) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: 24)
        p.putU32(Cmd.data, at: 0)
        p.putU16(UInt16(12 + payload.count), at: 6)
        p[12] = UInt8(ascii: "X"); p[13] = UInt8(ascii: "M"); p[14] = UInt8(ascii: "I"); p[15] = UInt8(ascii: "P")
        p.putU32(seq, at: 16)
        p[20] = count; p[21] = flags
        p.append(contentsOf: payload)
        return p
    }

    private func receiveLoop() {
        var lastHeard = Date(), lastHeartbeat = Date(), heartbeatSeq: UInt16 = 0
        while true {
            cond.lock(); let stop = ended != nil; cond.unlock()
            if stop { break }
            if let (b, _) = udp.receive(timeout: 0.1) {
                lastHeard = Date()
                handle(b)
            }
            let now = Date()
            if now.timeIntervalSince(lastHeard) > Self.silenceLimit {
                finish(.closed); log("[cloud] camera went silent"); break
            }
            if now.timeIntervalSince(lastHeartbeat) > 10 {
                var hb = [UInt8](repeating: 0, count: 8)
                hb.putU32(Cmd.heartbeat, at: 0); hb.putU16(heartbeatSeq, at: 4); hb.putU16(2, at: 6)
                udp.send(hb, to: peer)
                heartbeatSeq &+= 1; lastHeartbeat = now
            }
            retransmit(now)
        }
        udp.close()
    }

    private func retransmit(_ now: Date) {
        var resend: [[UInt8]] = []
        var failed = false
        cond.lock()
        for (seq, entry) in unacked where now.timeIntervalSince(entry.sent) >= Self.retransmitAfter {
            if now.timeIntervalSince(entry.first) > Self.giveUpAfter { failed = true; break }
            resend.append(entry.packet)
            unacked[seq]?.sent = now
        }
        cond.unlock()
        if failed { log("[cloud] camera stopped acknowledging data"); finish(.timeout); return }
        for p in resend { udp.send(p, to: peer) }
    }

    private func handle(_ b: [UInt8]) {
        guard b.count >= 4 else { return }
        switch b.u32(0) {
        case Cmd.helloReq where b.count >= 112:
            udp.send(Self.helloRsp(mySession, myUUID, b), to: peer)
        case Cmd.close, Cmd.closeEx:
            log("[cloud] camera closed the connection")
            finish(.closed)
        case Cmd.data where b.count >= 12:
            let innerLen = Int(b.u16(6))
            guard innerLen > 0, 12 + innerLen <= b.count else { return }
            let isXMIP = innerLen >= 12 && b[12] == UInt8(ascii: "X") && b[13] == UInt8(ascii: "M")
                && b[14] == UInt8(ascii: "I") && b[15] == UInt8(ascii: "P")
            guard isXMIP else { deliver(Array(b[12..<12 + innerLen])); return }
            let seq = b.u32(16), count = b[20], flags = b[21]
            if innerLen == 12 && flags & 0x01 != 0 { // ACK for our slices
                cond.lock()
                for i in 0..<UInt32(max(count, 1)) { unacked[seq &+ i] = nil }
                cond.broadcast()
                cond.unlock()
                return
            }
            guard flags & 0x02 != 0 else { return }
            cond.lock()
            if seq >= nextRecvSeq && reorder[seq] == nil {
                reorder[seq] = Array(b[24..<12 + innerLen])
                var released = false
                while let next = reorder.removeValue(forKey: nextRecvSeq) {
                    inbox.append(contentsOf: next); nextRecvSeq &+= 1; released = true
                }
                if released { cond.broadcast() }
            }
            cond.unlock()
            udp.send(Self.xmip(seq: seq, flags: 0x01), to: peer) // ACK (duplicates too, so the camera stops resending)
        default: break
        }
    }

    private func deliver(_ bytes: [UInt8]) {
        cond.lock(); inbox.append(contentsOf: bytes); cond.broadcast(); cond.unlock()
    }

    private func finish(_ error: SocketError) {
        cond.lock()
        if ended == nil { ended = error }
        cond.broadcast()
        cond.unlock()
    }

    // MARK: - XMByteStream

    func write(_ data: [UInt8]) throws {
        cond.lock(); defer { cond.unlock() }
        var offset = 0
        repeat {
            let deadline = Date().addingTimeInterval(sendTimeout)
            while ended == nil && unacked.count >= Self.sendWindow {
                guard cond.wait(until: deadline) else { throw SocketError.timeout }
            }
            if let ended { throw ended }
            let end = min(offset + Self.sliceSize, data.count)
            var flags: UInt8 = 0x02
            if offset == 0 { flags |= 0x04 }
            if end == data.count { flags |= 0x08 }
            let packet = Self.xmip(seq: sendSeq, flags: flags, payload: data[offset..<end])
            let now = Date()
            unacked[sendSeq] = (packet, now, now)
            sendSeq &+= 1
            udp.send(packet, to: peer)
            offset = end
        } while offset < data.count
    }

    private var available: Int { inbox.count - inboxOffset }

    private func take(_ n: Int) -> ArraySlice<UInt8> {
        let out = inbox[inboxOffset..<inboxOffset + n]
        inboxOffset += n
        if inboxOffset == inbox.count { inbox.removeAll(keepingCapacity: true); inboxOffset = 0 }
        else if inboxOffset > 1 << 20 { inbox.removeFirst(inboxOffset); inboxOffset = 0 }
        return out
    }

    func readExact(into buf: inout [UInt8], offset: Int, count: Int, timeout: TimeInterval) throws {
        cond.lock(); defer { cond.unlock() }
        var got = 0
        while got < count {
            if available > 0 {
                let n = min(available, count - got)
                let chunk = take(n)
                buf.replaceSubrange(offset + got..<offset + got + n, with: chunk)
                got += n
                continue
            }
            if let ended { throw ended }
            guard cond.wait(until: Date().addingTimeInterval(timeout)) || available > 0 || ended != nil else {
                throw SocketError.timeout
            }
        }
    }

    func readSome(max: Int, timeout: TimeInterval) throws -> [UInt8] {
        cond.lock(); defer { cond.unlock() }
        let deadline = Date().addingTimeInterval(timeout)
        while available == 0 {
            if let ended { throw ended }
            guard cond.wait(until: deadline) || available > 0 || ended != nil else { throw SocketError.timeout }
        }
        return Array(take(min(max, available)))
    }

    func waitReadable(_ timeout: TimeInterval) throws -> Bool {
        cond.lock(); defer { cond.unlock() }
        let deadline = Date().addingTimeInterval(timeout)
        while available == 0 && ended == nil {
            guard cond.wait(until: deadline) else { break }
        }
        return available > 0 || ended != nil
    }

    func setSendTimeout(_ timeout: TimeInterval) {
        cond.lock(); sendTimeout = timeout; cond.unlock()
    }

    /// Waits (up to `timeout`) until everything written has been acknowledged.
    func drain(timeout: TimeInterval) {
        cond.lock(); defer { cond.unlock() }
        let deadline = Date().addingTimeInterval(timeout)
        while ended == nil && !unacked.isEmpty {
            guard cond.wait(until: deadline) else { break }
        }
    }

    func shutdown() { finish(.closed) }

    func close() {
        cond.lock(); let open = ended == nil; cond.unlock()
        if open {
            // Best guess at the close layout (same head as hello); the DVRIP logout before it is what counts.
            var bye = [UInt8](repeating: 0, count: 108)
            bye.putU32(Cmd.close, at: 0)
            bye.putU32(mySession, at: 4)
            bye.putASCII(myUUID, at: 8, size: 100)
            udp.send(bye, to: peer)
        }
        finish(.closed)
    }
}

/// A blocking IPv4 UDP socket for the cloud handshake and stream.
final class UDPSocket {
    private let fd: Int32
    let localPort: UInt16

    init() throws {
        let s = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard s >= 0 else { throw SocketError.io(String(cString: strerror(errno))) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(s, $0, len) } }
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        var size: Int32 = 4 << 20 // video arrives in bursts
        setsockopt(s, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        fd = s
        localPort = UInt16(bigEndian: addr.sin_port)
    }

    private var closed = false
    private let closeLock = NSLock()

    func close() {
        closeLock.lock(); defer { closeLock.unlock() }
        if !closed { closed = true; Darwin.close(fd) }
    }

    static func address(_ ip: String, _ port: UInt16) -> sockaddr_in {
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        inet_pton(AF_INET, ip, &a.sin_addr)
        return a
    }

    /// IPv4 addresses for a host name (or the address itself).
    static func resolve(_ host: String) -> [String] {
        var hints = addrinfo(); hints.ai_family = AF_INET; hints.ai_socktype = SOCK_DGRAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0 else { return [] }
        defer { freeaddrinfo(res) }
        var out: [String] = []
        var p = res
        while let ai = p {
            if let sa = ai.pointee.ai_addr {
                var a = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                inet_ntop(AF_INET, &a, &buf, socklen_t(INET_ADDRSTRLEN))
                let s = String(cString: buf)
                if !out.contains(s) { out.append(s) }
            }
            p = ai.pointee.ai_next
        }
        return out
    }

    func send(_ data: [UInt8], to addr: sockaddr_in) {
        var a = addr
        _ = data.withUnsafeBytes { buf in
            withUnsafePointer(to: &a) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, buf.baseAddress, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    /// One datagram, or nil after `timeout`.
    func receive(timeout: TimeInterval) -> ([UInt8], sockaddr_in)? {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&pfd, 1, Int32(timeout * 1000)) > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: 65536)
        var from = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n = buf.withUnsafeMutableBytes { b in
            withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, b.baseAddress, 65536, 0, $0, &len) }
            }
        }
        guard n > 0 else { return nil }
        return (Array(buf[0..<n]), from)
    }

    /// Sends and waits for a reply starting with command `expect` (other datagrams are ignored).
    func request(_ data: [UInt8], to addr: sockaddr_in, timeout: TimeInterval, expect: UInt32) -> [UInt8]? {
        send(data, to: addr)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            guard let (b, _) = receive(timeout: deadline.timeIntervalSinceNow) else { return nil }
            if b.count >= 4 && b.u32(0) == expect { return b }
        }
        return nil
    }
}

private extension UInt32 {
    var littleEndianBytes: [UInt8] { [UInt8(self & 0xFF), UInt8(self >> 8 & 0xFF), UInt8(self >> 16 & 0xFF), UInt8(self >> 24)] }
}

private extension Array where Element == UInt8 {
    mutating func putASCII(_ s: String, at offset: Int, size: Int) {
        for (i, c) in s.utf8.prefix(size).enumerated() { self[offset + i] = c }
    }

    /// A NUL-terminated ASCII field.
    func ascii(_ offset: Int, _ size: Int) -> String {
        let field = self[offset..<Swift.min(offset + size, count)]
        let bytes = field.prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }
}
