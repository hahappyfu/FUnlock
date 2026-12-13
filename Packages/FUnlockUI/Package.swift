// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FUnlockUI",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FUnlockUI", targets: ["FUnlockUI"])
    ],
    targets: [
        .target(
            name: "FUnlockUI",
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "FUnlockUITests",
            dependencies: ["FUnlockUI"],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        )
    ]
)
