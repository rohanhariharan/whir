// swift-tools-version:6.0
import PackageDescription

// Jet for Linux: a prototype.
let package = Package(
    name: "jet-linux",
    dependencies: [
        .package(url: "https://github.com/moreSwift/swift-cross-ui", exact: "0.11.0"),
    ],
    targets: [
        .target(name: "DebianShim"),
        .systemLibrary(name: "CGtk4", pkgConfig: "gtk4"),
        .target(name: "CTerminal", dependencies: ["CGtk4"]),
        // Ghostty's terminal engine, built in Debian; see build.sh.
        .systemLibrary(name: "GhosttyVt", pkgConfig: "libghostty-vt-static"),
        .executableTarget(
            name: "jet-linux",
            dependencies: [
                "DebianShim",
                "CTerminal",
                "GhosttyVt",
                .product(name: "SwiftCrossUI", package: "swift-cross-ui"),
                .product(name: "GtkBackend", package: "swift-cross-ui"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
