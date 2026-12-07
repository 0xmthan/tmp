// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tmp",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Tmp", path: "Sources/Tmp"),
        .testTarget(name: "TmpTests", dependencies: ["Tmp"], path: "Tests/TmpTests"),
    ]
)
