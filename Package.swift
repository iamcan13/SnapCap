// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SnapCap",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "SnapCapCore"),
        .executableTarget(
            name: "SnapCapCLI",
            dependencies: ["SnapCapCore"]
        ),
        .executableTarget(
            name: "SnapCapApp",
            dependencies: ["SnapCapCore"]
        ),
    ]
)
