// swift-tools-version: 6.2
import PackageDescription

// The C interface of the Rust core (core/). The app links liblibmeeting_core.a, built by `cargo build --release`.
let package = Package(
    name: "CCore",
    products: [.library(name: "CCore", targets: ["CCore"])],
    targets: [.target(name: "CCore", path: ".", sources: ["shim.c"], publicHeadersPath: "include")]
)
