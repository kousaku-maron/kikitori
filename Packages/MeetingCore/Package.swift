// swift-tools-version:5.10
import PackageDescription

// What a meeting is on disk, and how several Macs share it: everything of the app that needs neither
// a screen, sound, nor macOS. Tested on Linux, so nothing here may import a framework of Apple's.
let package = Package(
    name: "MeetingCore",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "MeetingCore", targets: ["MeetingCore"]),
        .library(name: "MeetingFakes", targets: ["MeetingFakes"]),
    ],
    dependencies: [
        .package(path: "../MeetingSpeakers"),
        .package(path: "../KikitoriR2"),
    ],
    targets: [
        .target(name: "MeetingCore", dependencies: [
            .product(name: "SpeakerCues", package: "MeetingSpeakers"),
            .product(name: "KikitoriR2", package: "KikitoriR2"),
        ]),
        // Macs and a bucket that exist only in tests, for the tests of the app too.
        .target(name: "MeetingFakes", dependencies: ["MeetingCore"]),
        .testTarget(name: "MeetingCoreTests", dependencies: [
            "MeetingCore", "MeetingFakes",
            .product(name: "SpeakerScenes", package: "MeetingSpeakers"),
        ]),
    ]
)
