// swift-tools-version:5.10
import PackageDescription

// Measures what a list of terms does to the text of the Haas model. See README.md.
let package = Package(
    name: "terms",
    platforms: [.macOS("15.0")],
    dependencies: [.package(path: "../../Packages/HaasCoreML")],
    targets: [
        .executableTarget(name: "TermsEval", dependencies: [.product(name: "HaasCoreML", package: "HaasCoreML")]),
    ]
)
