// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VibeSpend",
    defaultLocalization: "ru",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "VibeSpend", targets: ["VibeSpend"]),
        .library(name: "VibeSpendCore", targets: ["VibeSpendCore"]),
    ],
    targets: [
        .target(
            name: "VibeSpendCore",
            path: "Sources/VibeSpendCore"
        ),
        .executableTarget(
            name: "VibeSpend",
            dependencies: ["VibeSpendCore"],
            path: "Sources/VibeSpend"
        ),
        .testTarget(
            name: "VibeSpendCoreTests",
            dependencies: ["VibeSpendCore"],
            path: "Tests/VibeSpendCoreTests"
        ),
    ]
)
