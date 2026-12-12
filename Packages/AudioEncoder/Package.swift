// swift-tools-version: 6.2
import PackageDescription

// The one step of an export that needs Apple frameworks: AAC and FLAC encoding. Everything else is in the Rust core.
let package = Package(
    name: "AudioEncoder",
    platforms: [.macOS(.v26)],
    products: [.library(name: "AudioEncoder", targets: ["AudioEncoder"])],
    targets: [
        .target(name: "AudioEncoder"),
        .testTarget(name: "AudioEncoderTests", dependencies: ["AudioEncoder"]),
    ]
)
