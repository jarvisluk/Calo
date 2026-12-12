// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Calo",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "CaloCore",
            targets: ["CaloCore"]
        ),
        .executable(
            name: "calo-cli",
            targets: ["CaloCLI"]
        )
    ],
    targets: [
        .target(
            name: "CaloCore",
            path: "Sources/CaloCore",
            resources: [
                .process("Resources")
            ]
        ),
        .executableTarget(
            name: "CaloCLI",
            dependencies: ["CaloCore"],
            path: "Sources/CaloCLI"
        ),
        .testTarget(
            name: "CaloCoreTests",
            dependencies: ["CaloCore"],
            path: "Tests/CaloCoreTests"
        )
    ]
)
