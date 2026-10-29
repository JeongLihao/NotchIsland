// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "NotchIsland",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "NotchIsland", path: "Sources"),
        .testTarget(name: "NotchIslandTests", dependencies: ["NotchIsland"])
    ]
)
