// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Reach",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Reach", targets: ["Reach"]),
    ],
    targets: [
        .target(name: "ReachCore"),
        .executableTarget(name: "Reach", dependencies: ["ReachCore"]),
        .testTarget(name: "ReachCoreTests", dependencies: ["ReachCore"]),
    ],
    // Swift 6 strict concurrency fights CGEventTap's C callbacks and NWConnection's
    // queue-based callbacks; the threading here is explicit (locks + serial queues).
    swiftLanguageModes: [.v5]
)
