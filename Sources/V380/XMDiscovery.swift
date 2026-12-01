import Darwin
import Foundation

/// A camera found on the local network.
public struct DiscoveredCamera: Identifiable, Hashable {
    public var id: String { "\(kind.rawValue):\(host)" }
    public var kind: CameraKind = .icsee
    public let host: String
    public let port: UInt16
    /// iCSee: from the broadcast search only (cameras found by the port scan have just an address).
    public let name: String?
    public let serial: String?
    public let mac: String?
    /// V380: the Device ID the camera announces.
    public var deviceId: UInt32? = nil
}

/// Finds cameras of both kinds on the local network at once.
public enum CameraDiscovery {
    public static func find(seconds: TimeInterval = 3) -> [DiscoveredCamera] {
        var icsee: [DiscoveredCamera] = [], v380: [DiscoveredCamera] = []
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) { icsee = XMDiscovery.find(seconds: seconds) }
        DispatchQueue.global().async(group: group) { v380 = V380Discovery.find(seconds: seconds) }
        group.wait()
        return v380 + icsee
    }
}

/// Finds V380 cameras on the local network: "NVDEVSEARCH^100" broadcast to UDP 10008; cameras answer on
/// UDP 10009 with "NVDEVRESULT^200^mac^ip^mask^gateway^…^port(9)^…^deviceID(12)…" (field layout from the
/// V380 SDK's DeviceScanner; "^100" replies are the older format, same positions for what we read).
public enum V380Discovery {
    public static func find(seconds: TimeInterval = 3) -> [DiscoveredCamera] {
        let rx = udpSocket(port: 10009), tx = udpSocket(port: 10008, broadcast: true)
        defer { if rx >= 0 { close(rx) }; if tx >= 0 { close(tx) } }
        guard rx >= 0 || tx >= 0 else { return [] }
        let request = Array("NVDEVSEARCH^100".utf8)
        let targets = ["255.255.255.255"] + XMDiscovery.localBroadcasts()
        var found: [String: DiscoveredCamera] = [:]
        let deadline = Date().addingTimeInterval(seconds)
        var lastSend = Date.distantPast
        var buffer = [UInt8](repeating: 0, count: 4096)
        while Date() < deadline {
            if Date().timeIntervalSince(lastSend) >= 1, tx >= 0 {
                for t in targets { XMDiscovery.sendTo(tx, request, t, 10008) }
                lastSend = Date()
            }
            var fds = [rx, tx].filter { $0 >= 0 }.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
            guard poll(&fds, nfds_t(fds.count), 200) > 0 else { continue }
            for pfd in fds where pfd.revents & Int16(POLLIN) != 0 {
                let n = recv(pfd.fd, &buffer, buffer.count, 0)
                guard n > 0 else { continue }
                let text = String(decoding: buffer[0..<n].prefix { $0 != 0 }, as: UTF8.self)
                guard text.hasPrefix("NVDEVRESULT") else { continue }
                let fields = text.split(separator: "^", omittingEmptySubsequences: false).map(String.init)
                guard fields.count > 12, let id = UInt32(fields[12].trimmingCharacters(in: .whitespaces)), id > 0 else { continue }
                let host = fields[3]
                found[host] = DiscoveredCamera(kind: .v380, host: host, port: UInt16(fields[9]) ?? 8800, name: nil,
                                               serial: nil, mac: fields[2].isEmpty ? nil : fields[2], deviceId: id)
            }
        }
        return found.values.sorted { $0.host < $1.host }
    }

    private static func udpSocket(port: UInt16, broadcast: Bool = false) -> Int32 {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return -1 }
        var on: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, size)
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &on, size)
        if broadcast { setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, size) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } == 0
        if !ok && !broadcast { close(fd); return -1 } // the sender works from any port
        return fd
    }
}

/// Finds iCSee / XMEye cameras on the local network, two ways at once:
/// - Xiongmai's IP search: a broadcast to UDP 34569 (message 1530), answered by message 1531 with the camera's
///   network settings, name and serial number. No login needed.
/// - A scan of the local subnet for the DVRIP port (TCP 34567), because some firmware ignores the search.
public enum XMDiscovery {
    public static let searchPort: UInt16 = 34569
    /// Diagnostics.
    public static var log: ((String) -> Void)?

    /// Blocks for about `seconds` (run it off the main thread).
    public static func find(seconds: TimeInterval = 3) -> [DiscoveredCamera] {
        let interfaces = localInterfaces()
        var found: [String: DiscoveredCamera] = [:]
        let lock = NSLock()
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) {
            let replies = search(interfaces, seconds: seconds)
            lock.lock(); for c in replies { found[c.host] = c }; lock.unlock() // richer than a bare scan hit
        }
        DispatchQueue.global().async(group: group) {
            let hosts = scan(interfaces, port: CameraConfig.defaultICSeePort)
            lock.lock()
            for h in hosts where found[h] == nil {
                found[h] = DiscoveredCamera(host: h, port: CameraConfig.defaultICSeePort, name: nil, serial: nil, mac: nil)
            }
            lock.unlock()
        }
        group.wait()
        return found.values.sorted { ipValue($0.host) < ipValue($1.host) }
    }

    // MARK: - Broadcast search

    private static func search(_ interfaces: [Interface], seconds: TimeInterval) -> [DiscoveredCamera] {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var on: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, size)
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &on, size)
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, size)
        // Cameras reply to port 34569 (some broadcast it), so listen there; fall back to any port.
        if !bind(fd, port: searchPort) { log?("[discover] port \(searchPort) busy: \(String(cString: strerror(errno)))"); _ = bind(fd, port: 0) }

        var request = [UInt8](repeating: 0, count: 20)
        request[0] = 0xFF
        request.putU16(1530, at: 14)
        // The limited broadcast alone isn't enough: a tested camera only answered its subnet's broadcast.
        let targets = ["255.255.255.255"] + interfaces.map(\.broadcast)
        func send() { for t in targets { sendTo(fd, request, t, searchPort) } }

        var results: [String: DiscoveredCamera] = [:]
        let deadline = Date().addingTimeInterval(seconds)
        var lastSend = Date.distantPast
        var buffer = [UInt8](repeating: 0, count: 65536)
        while Date() < deadline {
            if Date().timeIntervalSince(lastSend) >= 1 { send(); lastSend = Date() }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, 200) > 0 else { continue }
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = buffer.withUnsafeMutableBytes { b in
                withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, b.baseAddress, 65536, 0, $0, &len) }
                }
            }
            log?("[discover] \(n) bytes from \(addressString(from.sin_addr)) msg \(n >= 16 ? Int(buffer.u16(14)) : -1)")
            guard n > 20, buffer[0] == 0xFF, buffer.u16(14) == 1531 else { continue }
            let packet = Array(buffer[0..<n])
            let bodyLength = min(Int(packet.u32(16)), n - 20)
            guard let json = XMConnection.parseJSON(Array(packet[20..<20 + bodyLength])),
                  let common = json["NetWork.NetCommon"] as? [String: Any] else { log?("[discover] unparsed reply"); continue }
            var host = addressString(from.sin_addr)
            if let hex = common["HostIP"] as? String, let value = UInt32(hex.replacingOccurrences(of: "0x", with: ""), radix: 16) {
                host = addressString(in_addr(s_addr: value)) // little-endian, as stored in s_addr
            }
            let port = (common["TCPPort"] as? NSNumber).map { UInt16(truncatingIfNeeded: $0.intValue) } ?? CameraConfig.defaultICSeePort
            let text = { (key: String) -> String? in
                (common[key] as? String).map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
            }
            results[host] = DiscoveredCamera(host: host, port: port == 0 ? CameraConfig.defaultICSeePort : port,
                                             name: text("HostName"), serial: text("SN"), mac: text("MAC"))
        }
        return Array(results.values)
    }

    // MARK: - Port scan

    /// Hosts on the local subnets with `port` open. Non-blocking connects in batches (the default limit is
    /// 256 open files); each batch waits up to 0.7 s.
    private static func scan(_ interfaces: [Interface], port: UInt16) -> [String] {
        var hosts: [UInt32] = []
        for i in interfaces {
            // Large subnets: only the /24 around our own address.
            let mask = i.mask.byteSwapped < 0xFFFF_FC00 ? UInt32(0xFFFF_FF00).byteSwapped : i.mask
            let network = (i.address & mask).byteSwapped, size = (~mask).byteSwapped
            guard size >= 2 else { continue }
            for offset in 1..<size {
                let candidate = (network + offset).byteSwapped
                if candidate != i.address && !hosts.contains(candidate) { hosts.append(candidate) }
            }
        }
        var open: [String] = []
        var index = 0
        while index < hosts.count {
            let batch = hosts[index..<min(index + 64, hosts.count)]
            index += batch.count
            var pending: [(fd: Int32, host: UInt32)] = []
            for host in batch {
                let fd = socket(AF_INET, SOCK_STREAM, 0)
                guard fd >= 0 else { continue }
                _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
                var addr = sockaddr_in()
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = port.bigEndian
                addr.sin_addr = in_addr(s_addr: host)
                let r = withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                }
                if r == 0 || errno == EINPROGRESS { pending.append((fd, host)) } else { close(fd) }
            }
            let deadline = Date().addingTimeInterval(0.7)
            while !pending.isEmpty, Date() < deadline {
                var fds = pending.map { pollfd(fd: $0.fd, events: Int16(POLLOUT), revents: 0) }
                guard poll(&fds, nfds_t(fds.count), Int32(max(1, deadline.timeIntervalSinceNow * 1000))) > 0 else { break }
                var still: [(fd: Int32, host: UInt32)] = []
                for (i, entry) in pending.enumerated() {
                    if fds[i].revents == 0 { still.append(entry); continue }
                    var error: Int32 = 0
                    var len = socklen_t(MemoryLayout<Int32>.size)
                    getsockopt(entry.fd, SOL_SOCKET, SO_ERROR, &error, &len)
                    if error == 0 && fds[i].revents & Int16(POLLOUT) != 0 { open.append(addressString(in_addr(s_addr: entry.host))) }
                    close(entry.fd)
                }
                pending = still
            }
            for entry in pending { close(entry.fd) }
        }
        return open
    }

    // MARK: - Helpers

    private struct Interface {
        var address: UInt32   // network byte order, as in s_addr
        var mask: UInt32
        var broadcast: String
    }

    /// Up, broadcast-capable IPv4 interfaces (Wi-Fi, Ethernet), not loopback or VPN tunnels.
    private static func localInterfaces() -> [Interface] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var out: [Interface] = []
        var p = list
        while let ifa = p {
            defer { p = ifa.pointee.ifa_next }
            let flags = Int32(ifa.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0, flags & IFF_BROADCAST != 0,
                  let addr = ifa.pointee.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET),
                  let mask = ifa.pointee.ifa_netmask else { continue }
            let a = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let m = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            out.append(Interface(address: a, mask: m, broadcast: addressString(in_addr(s_addr: a | ~m))))
        }
        return out
    }

    private static func bind(_ fd: Int32, port: UInt16) -> Bool {
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } == 0
    }

    static func localBroadcasts() -> [String] { localInterfaces().map(\.broadcast) }

    static func sendTo(_ fd: Int32, _ data: [UInt8], _ ip: String, _ port: UInt16) {
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return }
        _ = data.withUnsafeBytes { buf in
            withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, buf.baseAddress, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    private static func addressString(_ a: in_addr) -> String {
        var a = a
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &a, &buf, socklen_t(INET_ADDRSTRLEN))
        return String(cString: buf)
    }

    private static func ipValue(_ s: String) -> UInt32 {
        var a = in_addr()
        return inet_pton(AF_INET, s, &a) == 1 ? a.s_addr.byteSwapped : 0
    }
}
