// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "RingStatus",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "RingStatus", path: "Sources/RingStatus"),
        .testTarget(name: "RingStatusTests", dependencies: ["RingStatus"], path: "Tests/RingStatusTests"),
    ]
)
