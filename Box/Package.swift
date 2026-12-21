// swift-tools-version:6.0
import PackageDescription

// The program each box runs in: one Linux VM, hosted by Apple's Containerization
// package. Apart from Whir itself, as it only runs on Apple silicon with macOS 26.
let package = Package(
    name: "whir-box",
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(url: "https://github.com/apple/containerization.git", exact: "0.61.0"),
    ],
    targets: [
        .executableTarget(
            name: "whir-box",
            dependencies: [
                .product(name: "Containerization", package: "containerization"),
                .product(name: "ContainerizationEXT4", package: "containerization"),
            ],
            path: "Sources/whir-box",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
