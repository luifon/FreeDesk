// swift-tools-version:6.0
import PackageDescription

// An example producer for the FreeDesk widget format: the weather widget.
// It is a separate program, as any producer is; it does not use FreeDesk's
// code.
let package = Package(
    name: "freedesk-weather",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "freedesk-weather", path: "Sources/freedesk-weather"),
    ]
)
