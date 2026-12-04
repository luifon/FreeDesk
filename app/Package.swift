// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "FreeDesk",
    platforms: [.macOS(.v14)],   // SCScreenshotManager, EKEventStore.requestFullAccessToEvents
    products: [
        // The executable product name sets the binary name: FreeDesk.
        .executable(name: "FreeDesk", targets: ["FreeDeskApp"]),
        .library(name: "FreeDeskCore", targets: ["FreeDeskCore"]),
    ],
    targets: [
        // Logic without AppKit UI. Everything that can be unit-tested lives here.
        .target(
            name: "FreeDeskCore",
            path: "Sources/FreeDeskCore"
        ),
        // AppKit UI, the notch, panels and the system adapters.
        .executableTarget(
            name: "FreeDeskApp",
            dependencies: ["FreeDeskCore"],
            path: "Sources/FreeDeskApp",
            swiftSettings: [
                // The notch code predates Swift 6 strict concurrency checking.
                .swiftLanguageMode(.v5),
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
            ]
        ),
        .testTarget(
            name: "FreeDeskCoreTests",
            dependencies: ["FreeDeskCore"],
            path: "Tests/FreeDeskCoreTests"
        ),
    ]
)
