// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ProperMultitask",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "ProperMultitask", targets: ["ProperMultitask"]),
               .executable(name: "TaskbarTrash", targets: ["TaskbarTrash"])],
    dependencies: [.package(path: "Vendor/GenieWarpMesh")],
    targets: [
        .target(name: "TaskbarCore", resources: [.process("Resources")]),
        .target(name: "TrackpadInput"),
        .executableTarget(name: "ProperMultitask", dependencies: ["TaskbarCore", "TrackpadInput", .product(name: "GenieWarpMesh", package: "GenieWarpMesh"), .product(name: "CGSPrivate", package: "GenieWarpMesh")],
                          linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ScreenCaptureKit")]),
        .executableTarget(name: "TaskbarTrash", dependencies:["TaskbarCore"],linkerSettings:[.linkedFramework("SystemConfiguration"),.linkedFramework("AppKit")]),
        .testTarget(name: "TaskbarCoreTests", dependencies: ["TaskbarCore"]),
        .testTarget(name: "RuntimeTests", dependencies: ["ProperMultitask", "TaskbarCore", .product(name: "GenieWarpMesh", package: "GenieWarpMesh")])
    ]
)
