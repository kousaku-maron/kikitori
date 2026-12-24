// swift-tools-version:5.10
import PackageDescription

// Measures what listening again to the places without text adds. See README.md.
let package = Package(
    name: "missed-speech",
    platforms: [.macOS("15.0")],
    dependencies: [
        .package(path: "../../Packages/HaasCoreML"), .package(path: "../../Packages/MeetingCore"), .package(path: "../../Packages/MeetingSpeakers"),
    ],
    targets: [
        .executableTarget(name: "MissedSpeechEval", dependencies: [
            .product(name: "HaasCoreML", package: "HaasCoreML"), .product(name: "MeetingCore", package: "MeetingCore"),
            .product(name: "SpeakerCues", package: "MeetingSpeakers"),
        ]),
    ]
)
