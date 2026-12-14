// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Jetport",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/stasel/WebRTC.git", exact: "159.0.0")
    ],
    targets: [
        .executableTarget(
            name: "Jetport",
            dependencies: [.product(name: "WebRTC", package: "WebRTC")],
            path: "Sources/Jetport"
        )
    ]
)
