// swift-tools-version: 6.0
// Swift Package Manager manifest:
// https://developer.apple.com/documentation/packagedescription
import PackageDescription

let package = Package(
    name: "Prorab",
    platforms: [
        // macOS 14+ gives us @Observable, modern NavigationSplitView, and MenuBarExtra.
        .macOS(.v14)
    ],
    products: [
        .library(name: "ProrabCore", targets: ["ProrabCore"]),
        .executable(name: "ProrabApp", targets: ["ProrabApp"]),
        .executable(name: "prorab", targets: ["ProrabCLI"])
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
            name: "CProrabPty",
            path: "Sources/CProrabPty",
            publicHeadersPath: "include"
        ),
        // Pure Swift core logic (no SwiftUI/AppKit) so it stays fast to test and easy to review.
        .target(
            name: "ProrabCore",
            dependencies: ["GhosttyVt", "CProrabPty"],
            path: "Sources/ProrabCore"
        ),
        .testTarget(
            name: "ProrabCoreTests",
            dependencies: ["ProrabCore"],
            path: "Tests/ProrabCoreTests"
        ),
        // Thin macOS SwiftUI + AppKit shell.
        .executableTarget(
            name: "ProrabApp",
            dependencies: ["ProrabCore"],
            path: "Sources/ProrabApp"
        ),
        // Command-line client for humans and LLM agents (`prorab status|logs|start|stop|restart|reload|check`).
        .executableTarget(
            name: "ProrabCLI",
            dependencies: ["ProrabCore"],
            path: "Sources/ProrabCLI"
        )
    ]
)
