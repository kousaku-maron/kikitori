// swift-tools-version:5.10
import PackageDescription

// MeetModel is the platform-neutral part (tree shape, Meet rules, CDP and AX conversion, speaker
// sources) and builds on Linux. MeetScreen is screen analysis. MeetSpeaker is the macOS front end.
let package = Package(
    name: "MeetSpeaker",
    platforms: [.macOS("14.2")],
    targets: [
        .target(name: "MeetModel", path: "Sources/MeetModel"),
        // Screen analysis: finds the highlighted tile in captured frames. The detector and the source
        // are platform-neutral; ScreenCaptureKit capture and Vision text reading are macOS only.
        .target(name: "MeetScreen", dependencies: ["MeetModel"], path: "Sources/MeetScreen"),
        .executableTarget(name: "MeetSpeaker", dependencies: ["MeetModel", "MeetScreen"], path: "Sources/MeetSpeaker"),
        .testTarget(name: "MeetModelTests", dependencies: ["MeetModel"], path: "Tests/MeetModelTests",
                    resources: [.copy("Fixtures")]),
        .testTarget(name: "MeetScreenTests", dependencies: ["MeetScreen", "MeetModel"], path: "Tests/MeetScreenTests"),
    ]
)
