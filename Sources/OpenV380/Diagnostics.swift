import Foundation
import os

/// Diagnostic log (Console.app, subsystem com.openv380.mac). Messages are marked public so they are readable;
/// never pass passwords, device IDs, or session tickets here. The latest lines are also kept in memory so the
/// iPhone app can show them (reading an iPhone's system log needs root on the Mac).
enum Diag {
    private static let logger = Logger(subsystem: "com.openv380.mac", category: "app")
    private static let lock = NSLock()
    private static var lines: [String] = []
    private static let keep = 400
    private static let clock: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f
    }()

    static func log(_ message: String) {
        logger.log("\(message, privacy: .public)")
        let line = "\(clock.string(from: Date())) \(message)"
        lock.lock()
        lines.append(line)
        if lines.count > keep { lines.removeFirst(lines.count - keep) }
        lock.unlock()
    }

    /// The most recent log lines, oldest first.
    static var recent: [String] {
        lock.lock(); defer { lock.unlock() }
        return lines
    }
}
