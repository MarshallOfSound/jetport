// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Jetport",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/stasel/WebRTC.git", exact: "159.0.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.11.0"),
    ],
    targets: [
        .executableTarget(
            name: "Jetport",
            dependencies: [
                .product(name: "WebRTC", package: "WebRTC"),
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/Jetport"
        )
    ]
)
