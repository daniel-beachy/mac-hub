// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacHub",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MacHub", targets: ["MacHub"]),
        .executable(name: "MacHubAwake", targets: ["MacHubAwake"]),
    ],
    targets: [
        // Tiny and dependency-free: shared by the keep-awake helper and the menu app.
        // Anything bigger (database, recorder, jobs) must live elsewhere, so that
        // nothing the helper links against can break it.
        .target(name: "KeepAwakeKit"),
        .executableTarget(name: "MacHubAwake", dependencies: ["KeepAwakeKit"]),
        .executableTarget(name: "MacHub", dependencies: ["KeepAwakeKit"]),
        .testTarget(name: "KeepAwakeKitTests", dependencies: ["KeepAwakeKit"]),
    ]
)
