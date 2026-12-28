// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ResetRadarCore",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "ResetRadarCore",
            targets: ["ResetRadarCore"]
        )
    ],
    targets: [
        .target(
            name: "ResetRadarCore",
            path: "Sources/ResetRadarCore"
        ),
        .testTarget(
            name: "ResetRadarCoreTests",
            dependencies: ["ResetRadarCore"],
            path: "Tests/ResetRadarCoreTests"
        )
    ]
)
