// swift-tools-version:6.0
import PackageDescription

// Third Intelligence's on-device package for the Haas speech models, with token times added.
// See README.md for where it comes from and what was changed.
let package = Package(
    name: "HaasCoreML",
    // The models need macOS 15, but the app that links this runs from 14.2, so the types that
    // load them are marked `@available(macOS 15, *)` instead.
    platforms: [.macOS("14.2")],
    products: [.library(name: "HaasCoreML", targets: ["HaasCoreML"])],
    targets: [
        .target(name: "HaasCoreML"),
        .testTarget(name: "HaasCoreMLTests", dependencies: ["HaasCoreML"]),
    ],
    swiftLanguageModes: [.v5]
)
