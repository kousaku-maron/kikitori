// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "MeetSpeaker",
    platforms: [.macOS("14.2")],
    targets: [
        .executableTarget(name: "MeetSpeaker", path: "Sources/MeetSpeaker"),
    ]
)
