// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "whir",
    platforms: [.macOS(.v14)],
    targets: [
        .binaryTarget(
            name: "GhosttyVt",
            path: "Vendor/ghostty/zig-out/lib/ghostty-vt.xcframework"
        ),
        .executableTarget(
            name: "whir",
            dependencies: ["GhosttyVt"],
            path: "Sources/whir",
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
