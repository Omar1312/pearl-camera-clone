// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PearlCoachCore",
    platforms: [
        // String form keeps PackageDescription 5.9 compatibility (the .v18 constant needs tools 6.0).
        .iOS("18.0"),
        .macOS("14.0"),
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
