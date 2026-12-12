// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GRFilmCamera",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "GRFilmCore",
            targets: ["GRFilmCore"]
        ),
        .executable(
            name: "grfilm-cli",
            targets: ["GRFilmCLI"]
        )
    ],
    targets: [
        .target(
            name: "GRFilmCore",
            path: "Sources/GRFilmCore",
            resources: [
                .process("Resources")
            ]
        ),
        .executableTarget(
            name: "GRFilmCLI",
            dependencies: ["GRFilmCore"],
            path: "Sources/GRFilmCLI"
        ),
        .testTarget(
            name: "GRFilmCoreTests",
            dependencies: ["GRFilmCore"],
            path: "Tests/GRFilmCoreTests"
        )
    ]
)
