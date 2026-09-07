// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacTaskbar",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MacTaskbar", targets: ["MacTaskbar"]),
               .executable(name: "TaskbarFixture", targets: ["TaskbarFixture"])],
    targets: [
        .target(name: "TaskbarCore"),
        .executableTarget(name: "MacTaskbar", dependencies: ["TaskbarCore"],
                          linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ScreenCaptureKit")]),
        .executableTarget(name: "TaskbarFixture"),
        .testTarget(name: "TaskbarCoreTests", dependencies: ["TaskbarCore"]),
        .testTarget(name: "ShelfRuntimeTests", dependencies: ["MacTaskbar", "TaskbarCore"])
    ]
)
