// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PearlCoachCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v14),
    ],
    products: [
        .library(name: "PearlCoachCore", targets: ["PearlCoachCore"]),
    ],
    targets: [
        .target(
            name: "PearlCoachCore",
            path: "Sources/PearlCoachCore"
        ),
        .testTarget(
            name: "PearlCoachCoreTests",
            dependencies: ["PearlCoachCore"],
            path: "Tests/PearlCoachCoreTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
