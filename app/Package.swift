// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "FreeDesk",
    platforms: [.macOS(.v14)],   // SCScreenshotManager, EKEventStore.requestFullAccessToEvents
    products: [
        // The executable product name sets the binary name: FreeDesk.
        .executable(name: "FreeDesk", targets: ["FreeDeskApp"]),
        .library(name: "FreeDeskCore", targets: ["FreeDeskCore"]),
        // Restores the macOS Dock settings when FreeDesk exits without doing it.
        .executable(name: "FreeDeskDockGuard", targets: ["FreeDeskDockGuard"]),
    ],
    targets: [
        // Logic without AppKit UI. Everything that can be unit-tested lives here.
        .target(
            name: "FreeDeskCore",
            path: "Sources/FreeDeskCore"
        ),
        // Declarations of private macOS functions, copied with their license
        // notice (see the header). Header only.
        .target(
            name: "FreeDeskPrivateApi",
            path: "Sources/FreeDeskPrivateApi",
            publicHeadersPath: "include"
        ),
        // AppKit UI, the notch, panels and the system adapters.
        .executableTarget(
            name: "FreeDeskApp",
            dependencies: ["FreeDeskCore", "FreeDeskPrivateApi"],
            path: "Sources/FreeDeskApp",
            swiftSettings: [
                // The notch code predates Swift 6 strict concurrency checking.
                .swiftLanguageMode(.v5),
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ScreenCaptureKit"),
            ]
        ),
        // Small helper that FreeDesk starts: waits for FreeDesk to exit and
        // restores the macOS Dock settings after a crash (see MacDockSettings).
        .executableTarget(
            name: "FreeDeskDockGuard",
            dependencies: ["FreeDeskCore"],
            path: "Sources/FreeDeskDockGuard"
        ),
        .testTarget(
            name: "FreeDeskCoreTests",
            dependencies: ["FreeDeskCore"],
            path: "Tests/FreeDeskCoreTests"
        ),
    ]
)
