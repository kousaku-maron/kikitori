// swift-tools-version:5.10
import PackageDescription

// WebRTC AEC3 is linked statically from .deps/, built by scripts/build-deps.sh.
let package = Package(
    name: "Kikitori",
    platforms: [.macOS("14.2")],
    dependencies: [.package(path: "Packages/MeetingSpeakers")],
    targets: [
        .target(
            name: "CEchoCancel",
            path: "Sources/CEchoCancel",
            cxxSettings: [
                .unsafeFlags(["-std=c++17", "-I.deps/src", "-I.deps/src/webrtc",
                              "-I.deps/build/subprojects/abseil-cpp-20240722.0",
                              "-I.deps/src/subprojects/abseil-cpp-20240722.0"]),
                .define("WEBRTC_POSIX"), .define("WEBRTC_MAC"),
            ],
            linkerSettings: [
                .unsafeFlags(["-L.deps/lib", "-lwebrtc-audio-processing-2"]),
                .linkedFramework("CoreFoundation"),
                .linkedLibrary("c++"),
            ]
        ),
        .executableTarget(name: "Kikitori", dependencies: [
            "CEchoCancel",
            .product(name: "MeetModel", package: "MeetingSpeakers"),
            .product(name: "SpeakerCues", package: "MeetingSpeakers"),
            .product(name: "MeetAX", package: "MeetingSpeakers"),
        ], path: "Sources/Kikitori"),
        .testTarget(name: "KikitoriTests", dependencies: ["Kikitori"], path: "Tests/KikitoriTests",
                    resources: [.copy("Fixtures")]),
    ]
)
