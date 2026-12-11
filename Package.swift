// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Heartbeat",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "HeartbeatKit", targets: ["HeartbeatKit"]),
        .executable(name: "HeartbeatApp", targets: ["HeartbeatApp"]),
        .executable(name: "heartbeat", targets: ["heartbeat"]),
    ],
    targets: [
        .target(name: "HeartbeatKit"),
        .executableTarget(name: "HeartbeatApp", dependencies: ["HeartbeatKit"]),
        .executableTarget(name: "heartbeat", dependencies: ["HeartbeatKit"]),
        .testTarget(name: "HeartbeatKitTests", dependencies: ["HeartbeatKit"]),
    ],
    swiftLanguageModes: [.v5]
)
