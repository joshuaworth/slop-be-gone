// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "SlopBeGone",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SlopEngine", targets: ["SlopEngine"]),
        .executable(name: "slopbegone", targets: ["slopbegone"]),
    ],
    targets: [
        .target(name: "SlopEngine"),
        .executableTarget(name: "slopbegone", dependencies: ["SlopEngine"]),
        .testTarget(name: "SlopEngineTests", dependencies: ["SlopEngine"]),
    ]
)
