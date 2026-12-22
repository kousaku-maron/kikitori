// swift-tools-version:5.10
import PackageDescription

// Platform-neutral Cloudflare R2 S3-compatible client and SigV4 signer for kikitori.
// Zero external dependencies. The read-only CLI lives in cli/ (Go).
let package = Package(
    name: "KikitoriR2",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "KikitoriR2", targets: ["KikitoriR2"]),
    ],
    targets: [
        .target(name: "KikitoriR2"),
        .testTarget(name: "KikitoriR2Tests", dependencies: ["KikitoriR2"]),
    ]
)
