// swift-tools-version:6.0
import PackageDescription

// Third Intelligence's on-device package for the Haas speech models, with token times added.
// See README.md for where it comes from and what was changed.

// What runs the model, reads sound, or asks macOS how a word is read. The rest is text, and is tested on Linux too.
#if os(Linux)
let macOnly = ["Decoder.swift", "Encoder.swift", "HaasTranscriber.swift", "MelFrontend.swift", "ModelStore.swift", "Sound.swift", "SoundMatcher.swift", "Speaker.swift", "StreamSession.swift"]
let macOnlyTests = ["ModelStoreTests.swift", "SoundMatcherTests.swift", "VoiceprintTests.swift"]
#else
let macOnly: [String] = [], macOnlyTests: [String] = []
#endif

let package = Package(
    name: "HaasCoreML",
    // Multifunction Core ML models (one encoder function per input window) need macOS 15.
    platforms: [.macOS(.v15)],
    products: [.library(name: "HaasCoreML", targets: ["HaasCoreML"])],
    targets: [
        .target(name: "HaasCoreML", exclude: macOnly),
        .testTarget(name: "HaasCoreMLTests", dependencies: ["HaasCoreML"], exclude: macOnlyTests),
    ],
    swiftLanguageModes: [.v5]
)
