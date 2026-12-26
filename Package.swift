// swift-tools-version:6.4
import PackageDescription

let package = Package(
    name: "Griphook",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "griphook", targets: ["griphook"]),
    ],
    targets: [
        .target(name: "GriphookCore"),
        .executableTarget(name: "griphook", dependencies: ["GriphookCore"]),
        .testTarget(name: "GriphookCoreTests", dependencies: ["GriphookCore"]),
    ]
)
