// swift-tools-version:5.10
import PackageDescription

// Platform-neutral Cloudflare R2 client, SigV4 signer, and read-only CLI for kikitori meeting logs.
// Zero external dependencies; builds and tests on macOS and Linux.
let package = Package(
    name: "KikitoriR2",
    platforms: [.macOS("14.2")],
    products: [
        .library(name: "KikitoriR2", targets: ["KikitoriR2"]),
        .executable(name: "kikitori-cli", targets: ["kikitori-cli"]),
    ],
    targets: [
        .target(name: "KikitoriR2"),
        .executableTarget(name: "kikitori-cli", dependencies: ["KikitoriR2"]),
        .testTarget(name: "KikitoriR2Tests", dependencies: ["KikitoriR2"]),
    ]
)
