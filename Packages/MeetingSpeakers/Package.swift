// swift-tools-version:5.10
import PackageDescription

// Who is speaking in a meeting, shared by the app and experiments/meet-speaker.
// MeetModel (the Meet page rules) and SpeakerCues (time-stamped cues and how they turn into names)
// are platform-neutral and tested on Linux. MeetAX reads the page through macOS accessibility.
let package = Package(
    name: "MeetingSpeakers",
    platforms: [.macOS("14.2")],
    products: [
        .library(name: "MeetModel", targets: ["MeetModel"]),
        .library(name: "SpeakerCues", targets: ["SpeakerCues"]),
        .library(name: "SpeakerScenes", targets: ["SpeakerScenes"]),
        .library(name: "MeetAX", targets: ["MeetAX"]),
    ],
    targets: [
        .target(name: "MeetModel"),
        .target(name: "SpeakerCues", dependencies: ["MeetModel"]),
        // Recorded calls played back through the rules, for tests only (Scenes/README.md).
        .target(name: "SpeakerScenes", dependencies: ["MeetModel", "SpeakerCues"]),
        .target(name: "MeetAX", dependencies: ["MeetModel", "SpeakerCues"]),
        .testTarget(name: "MeetModelTests", dependencies: ["MeetModel"], resources: [.copy("Fixtures")]),
        .testTarget(name: "SpeakerScenesTests", dependencies: ["SpeakerScenes"]),
        .testTarget(name: "SpeakerCuesTests", dependencies: ["SpeakerCues", "MeetModel"]),
    ]
)
