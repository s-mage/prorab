// swift-tools-version: 6.0
// Swift Package Manager manifest:
// https://developer.apple.com/documentation/packagedescription
import PackageDescription

let package = Package(
    name: "Vilicus",
    platforms: [
        // macOS 14+ gives us @Observable, modern NavigationSplitView, and MenuBarExtra.
        .macOS(.v14)
    ],
    products: [
        .library(name: "VilicusCore", targets: ["VilicusCore"]),
        .executable(name: "VilicusApp", targets: ["VilicusApp"]),
        .executable(name: "vilicus", targets: ["VilicusCLI"])
    ],
    targets: [
        // Prebuilt universal macOS static library + C headers for libghostty-vt.
        // Run ./scripts/fetch-libghostty.sh to download and verify SHA-256.
        // https://lib.ghostty.org/vt/
        .binaryTarget(
            name: "GhosttyVt",
            path: "Vendor/ghostty-vt.xcframework"
        ),
        // Tiny async-signal-safe C wrapper for POSIX openpty + fork + setsid + TIOCSCTTY + execve.
        // Swift marks fork() unavailable on macOS because Swift runtime calls are not fork-safe.
        .target(
            name: "CVilicusPty",
            path: "Sources/CVilicusPty",
            publicHeadersPath: "include"
        ),
        // Pure Swift core logic (no SwiftUI/AppKit) so it stays fast to test and easy to review.
        .target(
            name: "VilicusCore",
            dependencies: ["GhosttyVt", "CVilicusPty"],
            path: "Sources/VilicusCore"
        ),
        .testTarget(
            name: "VilicusCoreTests",
            dependencies: ["VilicusCore"],
            path: "Tests/VilicusCoreTests"
        ),
        // Thin macOS SwiftUI + AppKit shell.
        .executableTarget(
            name: "VilicusApp",
            dependencies: ["VilicusCore"],
            path: "Sources/VilicusApp"
        ),
        // Command-line client for humans and LLM agents (`vilicus status|logs|start|stop|restart|reload|check`).
        .executableTarget(
            name: "VilicusCLI",
            dependencies: ["VilicusCore"],
            path: "Sources/VilicusCLI"
        )
    ]
)
