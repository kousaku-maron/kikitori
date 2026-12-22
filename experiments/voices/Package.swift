// swift-tools-version:5.10
import PackageDescription

// Scores separated voices against who really spoke. See README.md.
let package = Package(
    name: "voices",
    platforms: [.macOS("15.0")],
    dependencies: [.package(path: "../../Packages/MeetingSpeakers")],
    targets: [
        .executableTarget(name: "VoiceScore", dependencies: [.product(name: "SpeakerCues", package: "MeetingSpeakers")]),
    ]
)
