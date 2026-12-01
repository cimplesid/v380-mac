import Foundation
import V380

// Usage:
//   v380probe <deviceId> <password> [seconds=10] [out=probe.h26x] [options]          V380 (cloud)
//   v380probe --icsee <ip[:port]> <user> <password> [seconds] [out] [options]        iCSee / XMEye (LAN)
// Options:
//   --sd                 sub stream instead of main
//   --talk               play a short chime on the camera's speaker instead of recording video
//   --list YYYY-MM-DD    list SD-card recordings for that day
//   --play YYYY-MM-DD    play the day's first recording into the output file
//   --serial @file       iCSee: expected serial number (a different camera at the IP is refused)
//   --cloud-first        iCSee: with --serial, connect like the app with Remote access on (cloud, then LAN)
//   --discover           list iCSee / XMEye cameras on the local network
//   --remote             iCSee: read the serial over the LAN, then connect only through the iCSee cloud
//   --fallback           iCSee: like --remote, but with an unreachable LAN address so the session falls back itself
//   --seek N             with --play: start N seconds in (first recording long enough)
//   --light on|off       switch the white light, then exit
//   --ptz left|right|up|down   during live: move for 1 s, then stop
let usage = """
usage: v380probe <deviceId> <password> [seconds] [outfile] [--sd] [--talk] [--list|--play YYYY-MM-DD [--seek N]] [--light on|off]
       v380probe --icsee <ip[:port]> <user> <password> [seconds] [outfile] [same options]

"""
var args = Array(CommandLine.arguments.dropFirst())

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let value = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return value
}
func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(message.data(using: .utf8)!)
    exit(2)
}

let listDay = option("--list"), playDay = option("--play"), light = option("--light"), ptz = option("--ptz")
let seek = option("--seek").flatMap { UInt32($0) } ?? 0
// --audio-dump FILE: every audio frame's payload (as delivered: decrypted), each as u32 LE length + bytes.
let audioDump: FileHandle? = option("--audio-dump").flatMap { path in
    FileManager.default.createFile(atPath: path, contents: nil)
    return FileHandle(forWritingAtPath: path)
}
let sub = flag("--sd"), talkTest = flag("--talk"), icsee = flag("--icsee"), remote = flag("--remote"), fallback = flag("--fallback")

// --v380-pwchange-check NEWPW@file: format check for the V380 password change. Finds the V380 on the LAN,
// sends the change with a deliberately wrong current password, and expects "wrong password" (1012).
if let i = CommandLine.arguments.firstIndex(of: "--v380-pwchange-check"), i + 1 < CommandLine.arguments.count {
    let newPw = (try? String(contentsOfFile: (CommandLine.arguments[i + 1] as NSString).expandingTildeInPath, encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard let cam = V380Discovery.find().first, let id = cam.deviceId else { fail("no V380 found on the LAN\n") }
    let session = V380Session(config: CameraConfig(port: cam.port, deviceId: id, password: "wrong-check-\(Int.random(in: 1000...9999))"))
    session.log = { print($0) }
    let relays = ["159.138.42.230"] + ((try? CloudDispatch.relayIPs(deviceId: id)) ?? []).filter { $0 != "159.138.42.230" }
    print("[check] V380 found on LAN; \(relays.count) relay(s); sending change with a wrong current password")
    for (n, relay) in relays.prefix(4).enumerated() {
        session.useRelay(relay)
        do { try session.changePassword(to: newPw); print("[check] relay #\(n): UNEXPECTED, camera accepted the change; new password is in the file"); break }
        catch { print("[check] relay #\(n): \(error)"); if case V380Error.wrongPassword = error { break } }
    }
    exit(0)
}

// --v380-rename-account @pwfile: repair. Logs in to the V380 found on the LAN as "admin" with the password in the
// file, renames the account to the device ID (keeping the password), then checks a device-ID login works.
if let i = CommandLine.arguments.firstIndex(of: "--v380-rename-account"), i + 1 < CommandLine.arguments.count {
    let pw = password(CommandLine.arguments[i + 1])
    guard let cam = V380Discovery.find().first, let id = cam.deviceId else { fail("no V380 found on the LAN\n") }
    let session = V380Session(config: CameraConfig(port: cam.port, deviceId: id, username: "admin", password: pw))
    session.log = { print($0) }
    do {
        try session.authenticateAnywhere()
        print("[rename] logged in as \(session.loginUsername == "admin" ? "admin" : "device ID")")
        try session.renameAccount(to: String(id))
        print("[rename] camera accepted the rename; checking a device-ID login")
        Thread.sleep(forTimeInterval: 3)
        let check = V380Session(config: CameraConfig(port: cam.port, deviceId: id, username: String(id), password: pw))
        check.log = { print("check " + $0) }
        try check.authenticateAnywhere()
        print("[rename] OK: logs in with the device ID as username again")
    } catch { print("[rename] failed: \(error)") }
    exit(0)
}

// --discover: list iCSee / XMEye cameras on the local network, then exit.
if CommandLine.arguments.contains("--discover") {
    let t0 = Date()
    if CommandLine.arguments.contains("-v") { XMDiscovery.log = { print($0) } }
    let found = CameraDiscovery.find()
    for c in found {
        if c.kind == .v380 {
            print("V380   \(c.host):\(c.port)  device ID \(c.deviceId.map { _ in "found" } ?? "-")  mac \(c.mac ?? "-")")
        } else {
            print("iCSee  \(c.host):\(c.port)  \(c.name ?? "-")  serial \(c.serial == nil ? "unknown" : "known")  mac \(c.mac ?? "-")")
        }
    }
    print(String(format: "[discover] %d camera(s) in %.1fs", found.count, Date().timeIntervalSince(t0)))
    exit(0)
}

/// "@path" reads the password from a file, so it stays off the command line.
func password(_ arg: String) -> String {
    guard arg.hasPrefix("@") else { return arg }
    let path = (String(arg.dropFirst()) as NSString).expandingTildeInPath
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { fail("can't read password file \(path)\n") }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
}

var config: CameraConfig
if icsee {
    guard args.count >= 3 else { fail(usage) }
    let parts = args[0].split(separator: ":")
    config = CameraConfig(icseeHost: String(parts[0]), port: parts.count > 1 ? UInt16(parts[1]) ?? 34567 : 34567,
                          username: args[1], password: password(args[2]), hd: !sub)
    args.removeFirst(3)
    // --serial @file: the camera's expected serial (the LAN connection then checks it matches).
    if let serialArg = option("--serial") { config.serial = password(serialArg) }
    // --cloud-first: Remote access on with the --serial given (the app's order: cloud, then LAN).
    if flag("--cloud-first") { config.remote = true }
    if remote || fallback {
        // Read the serial over the LAN, then go through the iCSee cloud only.
        do { config.serial = try XMSession.fetchSerial(config); config.remote = true }
        catch { fail("can't read the serial over the LAN: \(error)\n") }
        print("[remote] serial read from the camera")
        // --fallback: pretend to be away from home (unreachable LAN address) and let the session fall back itself.
        if fallback { config.host = "192.0.2.1"; print("[remote] LAN address replaced with an unreachable one") }
    }
} else {
    // "lan" as the device ID: the V380 found by the LAN search (keeps the ID off the command line).
    var deviceId = UInt32(args.first ?? "")
    if args.first == "lan" { deviceId = V380Discovery.find().first?.deviceId }
    guard args.count >= 2, let deviceId else { fail(usage) }
    config = CameraConfig(deviceId: deviceId, password: password(args[1]), hd: !sub)
    args.removeFirst(2)
}
let seconds = args.count > 0 ? Double(args[0]) ?? 10 : 10
let outPath = args.count > 1 ? args[1] : "probe.h26x"

let session = makeCameraSession(config)
session.log = { print($0) }
if remote && !fallback, let xm = session as? XMSession { xm.forcedRoute = .remote }

func day(_ s: String) -> (Int, Int, Int) {
    let p = s.split(separator: "-").compactMap { Int($0) }
    guard p.count == 3 else { fail("dates are YYYY-MM-DD\n") }
    return (p[0], p[1], p[2])
}

if let light {
    do {
        try session.authenticateAnywhere()
        if config.kind == .v380 { _ = try session.startLive() } // V380 controls ride on the live socket
        session.setLight(light == "on" ? .on : light == "off" ? .off : .auto)
        Thread.sleep(forTimeInterval: 3)
        print("[light] sent \(light)")
    } catch { print("[error] \(error)"); exit(1) }
    session.close()
    exit(0)
}

if let listDay {
    do {
        try session.authenticateAnywhere()
        let (y, m, d) = day(listDay)
        let list = try session.listRecordings(year: y, month: m, day: d)
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "HH:mm:ss"
        for s in list {
            let t = { (v: UInt32) in f.string(from: Date(timeIntervalSince1970: TimeInterval(v))) }
            print("\(t(s.start))-\(t(s.end)) \(s.kind.map { "\($0)" } ?? "type \(s.rawType)") \(s.fileName ?? "#\(s.id)")")
        }
        print("[list] \(list.count) recordings")
    } catch { print("[error] \(error)"); exit(1) }
    session.close()
    exit(0)
}

if talkTest {
    do {
        try session.authenticateAnywhere()
        let talk = try session.openTalk()
        print("[talk] channel open, sending 3 s of audio")
        // Alternating 660 Hz / 880 Hz, 0.5 s each, paced in real time like a microphone.
        let block = talk.samplesPerBlock
        let started = Date()
        var n = 0
        while n < 24000 {
            let samples = (0..<block).map { i -> Int16 in
                let t = Double(n + i) / 8000
                let freq = Int(t * 2) % 2 == 0 ? 660.0 : 880.0
                return Int16(sin(2 * .pi * freq * t) * 12000)
            }
            try talk.send(samples)
            n += block
            let due = started.addingTimeInterval(Double(n) / 8000)
            if due > Date() { Thread.sleep(until: due) }
        }
        Thread.sleep(forTimeInterval: 0.5)
        talk.close()
        print("[talk] done")
    } catch {
        print("[error] \(error)")
        exit(1)
    }
    session.close()
    exit(0)
}

FileManager.default.createFile(atPath: outPath, contents: nil)
let out = FileHandle(forWritingAtPath: outPath)!
var videoFrames = 0, keyFrames = 0, audioFrames = 0, bytes = 0
var audioSample: [UInt8] = []
let started = Date()

DispatchQueue.global().asyncAfter(deadline: .now() + seconds + 12) { session.cancel() }

do {
    let t0 = Date()
    try session.authenticateAnywhere()
    print(String(format: "[time] auth %.2fs", Date().timeIntervalSince(t0)))
    if let playDay {
        let (y, m, d) = day(playDay)
        let all = try session.listRecordings(year: y, month: m, day: d)
        let latest = CommandLine.arguments.contains("--latest")
        guard let first = latest ? all.last : all.first(where: { $0.end > $0.start + seek }) else { fail("no recording that day longer than \(seek)s\n") }
        _ = try session.startPlayback(first, from: first.start + seek)
    } else {
        let info = try session.startLive()
        print(String(format: "[time] stream ready %.2fs  %dx%d", Date().timeIntervalSince(t0), info.width, info.height))
        if let ptz {
            let d: PTZDirection = ["left": .left, "right": .right, "up": .up, "down": .down][ptz] ?? .left
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { session.ptzMove(d) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { session.ptzStop(); print("[ptz] moved \(ptz) for 1 s") }
        }
    }
    var firstFrameLogged = false
    let onFrame: (MediaFrame) -> Void = { frame in
        if frame.kind == .video {
            if !firstFrameLogged {
                firstFrameLogged = true
                print(String(format: "[time] first video frame %.2fs  ts=%llu head=%@", Date().timeIntervalSince(t0), frame.timestamp,
                             frame.payload.prefix(8).map { String(format: "%02x", $0) }.joined()))
            }
            videoFrames += 1; if frame.isKeyFrame { keyFrames += 1 }
            bytes += frame.payload.count
            out.write(Data(frame.payload))
        } else {
            audioFrames += 1
            if let audioDump {
                var n = UInt32(frame.payload.count).littleEndian
                audioDump.write(Data(bytes: &n, count: 4)); audioDump.write(Data(frame.payload))
            }
            if audioSample.isEmpty { audioSample = Array(frame.payload.prefix(24)); print("[audio] first \(frame.audioCodec.map { "\($0)" } ?? "?") len=\(frame.payload.count) head=\(audioSample.map { String(format: "%02x", $0) }.joined())") }
        }
        if Date().timeIntervalSince(started) > seconds + 3 { session.cancel() }
    }
    if playDay != nil { try session.receivePlayback(onFrame) } else { try session.receiveFrames(onFrame) }
} catch {
    if videoFrames == 0 { print("[error] \(error)") }
}
if playDay != nil { session.stopPlayback() }
session.close()
try? out.close()
print("[done] video=\(videoFrames) key=\(keyFrames) audio=\(audioFrames) bytes=\(bytes) -> \(outPath)")
