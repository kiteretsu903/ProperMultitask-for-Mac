// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ProperTaskbar",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "ProperTaskbar", targets: ["MacTaskbar"]),
               .executable(name: "TaskbarFixture", targets: ["TaskbarFixture"]),
               .executable(name: "TaskbarTrash", targets: ["TaskbarTrash"])],
    dependencies: [.package(path: "Vendor/GenieWarpMesh")],
    targets: [
        .target(name: "TaskbarCore", resources: [.process("Resources")]),
        .target(name: "TrackpadInput"),
        .executableTarget(name: "MacTaskbar", dependencies: ["TaskbarCore", "TrackpadInput", .product(name: "GenieWarpMesh", package: "GenieWarpMesh"), .product(name: "CGSPrivate", package: "GenieWarpMesh")],
                          linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ScreenCaptureKit")]),
        .executableTarget(name: "TaskbarFixture"),
        .executableTarget(name: "TaskbarTrash", dependencies:["TaskbarCore"],linkerSettings:[.linkedFramework("SystemConfiguration"),.linkedFramework("AppKit")]),
        .testTarget(name: "TaskbarCoreTests", dependencies: ["TaskbarCore"]),
        .testTarget(name: "ShelfRuntimeTests", dependencies: ["MacTaskbar", "TaskbarCore", .product(name: "GenieWarpMesh", package: "GenieWarpMesh")])
    ]
)
