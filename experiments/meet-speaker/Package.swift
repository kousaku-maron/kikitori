// swift-tools-version:5.10
import PackageDescription

// The Meet rules (MeetModel) and the accessibility reading (MeetAX) live in
// Packages/MeetingSpeakers, which the app uses too. MeetScreen is screen analysis and the first
// design for choosing a source, kept for measuring. MeetSpeaker is the macOS front end.
let model = Target.Dependency.product(name: "MeetModel", package: "MeetingSpeakers")

let package = Package(
    name: "MeetSpeaker",
    platforms: [.macOS("14.2")],
    dependencies: [.package(path: "../../Packages/MeetingSpeakers")],
    targets: [
        // Screen analysis: finds the highlighted tile in captured frames. The detector and the source
        // are platform-neutral; ScreenCaptureKit capture and Vision text reading are macOS only.
        .target(name: "MeetScreen", dependencies: [model], path: "Sources/MeetScreen"),
        .executableTarget(name: "MeetSpeaker", dependencies: [model, "MeetScreen", .product(name: "MeetAX", package: "MeetingSpeakers"),
                                                            .product(name: "SpeakerCues", package: "MeetingSpeakers"),
                                                            .product(name: "SpeakerScenes", package: "MeetingSpeakers")], path: "Sources/MeetSpeaker"),
        .testTarget(name: "MeetScreenTests", dependencies: ["MeetScreen", model], path: "Tests/MeetScreenTests"),
    ]
)
