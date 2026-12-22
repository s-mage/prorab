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
        .executable(name: "Vilicus", targets: ["VilicusApp"])
    ],
    targets: [
        // Pure Swift core logic (no SwiftUI/AppKit) so it stays fast to test and easy to review.
        .target(
            name: "VilicusCore",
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
        )
    ]
)
