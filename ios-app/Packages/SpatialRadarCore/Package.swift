// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SpatialRadarCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "SpatialRadarCore",
            targets: ["SpatialRadarCore"]
        )
    ],
    targets: [
        .target(
            name: "SpatialRadarCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "SpatialRadarCoreTests",
            dependencies: ["SpatialRadarCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
