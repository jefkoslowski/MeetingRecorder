// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MeetingKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [.library(name: "MeetingKit", targets: ["MeetingKit"])],
    targets: [
        .target(name: "MeetingKit"),
        .testTarget(name: "MeetingKitTests", dependencies: ["MeetingKit"]),
    ]
)
