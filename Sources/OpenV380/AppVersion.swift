import Foundation

/// The version stamped into Info.plist by build-app.sh (VERSION file, commit count, commit hash).
enum AppVersion {
    static let short = info("CFBundleShortVersionString") ?? "dev"
    static let build = info("CFBundleVersion") ?? "0"
    static let commit = info("OpenV380Commit")

    /// e.g. "1.0.0 (42, 7d9a4a7)"; "dev" when run from `swift run` without a bundle.
    static var description: String {
        "\(short) (\(build)\(commit.map { ", \($0)" } ?? ""))"
    }

    private static func info(_ key: String) -> String? {
        Bundle.main.object(forInfoDictionaryKey: key) as? String
    }
}
