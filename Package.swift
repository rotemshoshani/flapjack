// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Flapjack",
    platforms: [.macOS(.v14)],
    targets: [
        // Pure logic: no AppKit, no Accessibility. Everything here is unit tested.
        .target(name: "StackCore"),
        // The macOS side: Accessibility, hotkeys, menu bar.
        .executableTarget(name: "Flapjack", dependencies: ["StackCore"]),
        .testTarget(name: "StackCoreTests", dependencies: ["StackCore"]),
        .testTarget(name: "FlapjackTests", dependencies: ["Flapjack", "StackCore"]),
    ]
)
