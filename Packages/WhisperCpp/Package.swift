// swift-tools-version: 5.10
import PackageDescription

// The prebuilt whisper.cpp framework. Kept out of the root package so WhisperCore still builds on Linux.
let package = Package(
    name: "WhisperCpp",
    platforms: [.macOS(.v14)],
    products: [.library(name: "WhisperCpp", targets: ["whisper"])],
    targets: [
        // Fetched by scripts/fetch-whisper.sh; Xcode's own download of the release archive stalled.
        .binaryTarget(name: "whisper", path: "whisper.xcframework")
    ]
)
