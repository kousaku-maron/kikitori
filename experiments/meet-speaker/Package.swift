// swift-tools-version:5.10
import PackageDescription

// MeetModel is the platform-neutral part (tree shape, Meet rules, CDP and AX conversion) and
// builds on Linux. MeetSpeaker is the macOS AX front end.
let package = Package(
    name: "MeetSpeaker",
    platforms: [.macOS("14.2")],
    targets: [
        .target(name: "MeetModel", path: "Sources/MeetModel"),
        .executableTarget(name: "MeetSpeaker", dependencies: ["MeetModel"], path: "Sources/MeetSpeaker"),
        .testTarget(name: "MeetModelTests", dependencies: ["MeetModel"], path: "Tests/MeetModelTests",
                    resources: [.copy("Fixtures")]),
    ]
)
