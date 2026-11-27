// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "WhisperCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "WhisperCore", targets: ["WhisperCore"])],
    targets: [
        .target(name: "WhisperCore"),
        .testTarget(name: "WhisperCoreTests", dependencies: ["WhisperCore"])
    ]
)
