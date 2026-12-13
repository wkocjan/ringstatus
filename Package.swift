// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "RingStatus",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        .executableTarget(
            name: "RingStatus",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/RingStatus",
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "RingStatusTests", dependencies: ["RingStatus"], path: "Tests/RingStatusTests"),
    ]
)
