// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "OpenV380",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [
        // The camera protocols (V380 cloud, iCSee LAN + cloud), shared by the Mac and iPhone apps.
        .library(name: "V380", targets: ["V380"]),
    ],
    targets: [
        // Native implementation of the V380 (Macrovideo) camera protocol on TCP 8800.
        .target(name: "V380"),
        // Menu bar app: one click (or ⌃⌥V) opens the live feed.
        .executableTarget(name: "OpenV380", dependencies: ["V380"]),
        // Command-line probe used to test the protocol against a real camera.
        .executableTarget(name: "v380probe", dependencies: ["V380"]),
    ]
)
