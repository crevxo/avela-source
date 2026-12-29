// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Avela",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "Avela",
            path: "Sources/Avela",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "AvelaTests",
            dependencies: ["Avela"],
            path: "Tests/AvelaTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
