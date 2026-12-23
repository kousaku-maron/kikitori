// swift-tools-version:5.10
import PackageDescription

// WebRTC AEC3 is linked statically from .deps/, built by scripts/build-deps.sh.
let package = Package(
    name: "Kikitori",
    platforms: [.macOS("15.0")],
    dependencies: [
        .package(path: "Packages/MeetingSpeakers"),
        // Transcribes on this Mac (Packages/HaasCoreML/README.md).
        .package(path: "Packages/HaasCoreML"),
        // Tells voices apart on this Mac (docs/voice-separation.md).
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.7"),
        // Updates the app (docs/release.md). Its tools sign the releases, so they come from the same pin.
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.11.0"),
        // Cloudflare R2 S3-compatible sync client for the macOS app (docs/r2-sync.md).
        .package(path: "Packages/KikitoriR2"),
        // The meetings on disk and how several Macs share them, without anything of macOS.
        .package(path: "Packages/MeetingCore"),
    ],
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
            .product(name: "FluidAudio", package: "FluidAudio"),
            .product(name: "HaasCoreML", package: "HaasCoreML"),
            .product(name: "Sparkle", package: "Sparkle"),
            .product(name: "KikitoriR2", package: "KikitoriR2"),
            .product(name: "MeetingCore", package: "MeetingCore"),
        ], path: "Sources/Kikitori", linkerSettings: [
            // scripts/build-app.sh puts Sparkle.framework there.
            .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
        ]),
        .testTarget(name: "KikitoriTests", dependencies: [
            "Kikitori",
            .product(name: "SpeakerScenes", package: "MeetingSpeakers"),
            .product(name: "MeetingFakes", package: "MeetingCore"),
        ], path: "Tests/KikitoriTests"),
    ]
)
