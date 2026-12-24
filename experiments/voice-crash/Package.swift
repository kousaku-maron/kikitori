// swift-tools-version:5.10
import PackageDescription

// Tells the voices of a track apart over and over, to see how often Core ML crashes. See README.md.
let package = Package(
    name: "voice-crash",
    platforms: [.macOS("15.0")],
    dependencies: [
        .package(path: "../../Packages/MeetingSpeakers"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.7"),
    ],
    targets: [
        .executableTarget(name: "VoiceCrash", dependencies: [
            .product(name: "FluidAudio", package: "FluidAudio"),
            .product(name: "SpeakerCues", package: "MeetingSpeakers"),
        ]),
    ]
)
