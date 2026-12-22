// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "EchoEval",
    platforms: [.macOS("15.0")],
    targets: [
        .systemLibrary(name: "CSpeexDSP", path: "Sources/CSpeexDSP", pkgConfig: "speexdsp",
                       providers: [.brew(["speexdsp"])]),
        .executableTarget(name: "EchoEval", dependencies: ["CSpeexDSP"], path: "Sources/EchoEval"),
    ]
)
