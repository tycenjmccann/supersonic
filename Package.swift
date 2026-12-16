// swift-tools-version: 6.0
// SuperSonic: a voice agent for the Mac built on Amazon Nova Sonic.
// One native app, no helper process, no third-party packages.
import PackageDescription

let package = Package(
    name: "SuperSonic",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "SuperSonic", targets: ["SuperSonic"]),
        .executable(name: "supersonic-cli", targets: ["supersonic-cli"]),
        .executable(name: "sonic-probe", targets: ["sonic-probe"]),
    ],
    targets: [
        // Shared types and the contracts between the parts. No logic.
        .target(name: "SuperSonicTypes"),
        // Amazon Bedrock without an SDK: credentials, signing, the Nova Sonic voice stream, the vision call.
        .target(name: "SonicKit", dependencies: ["SuperSonicTypes"]),
        // Reading and operating the Mac: Accessibility tree, mouse and keyboard, screenshots, opening apps.
        .target(name: "MacControl", dependencies: ["SuperSonicTypes"]),
        // Microphone in and voice out with echo cancellation.
        .target(name: "SonicAudio", dependencies: ["SuperSonicTypes", "SonicAudioObjC"]),
        // AVAudioEngine raises Objective-C exceptions; this turns them into errors Swift can handle.
        .target(name: "SonicAudioObjC"),
        // Video files on this Mac: cutting a file and making a small copy for the video model.
        .target(name: "SonicVideo", dependencies: ["SuperSonicTypes"]),
        // The agent: tools, prompt, dispatch, safety, the session that ties voice, audio and the Mac together.
        .target(name: "SuperSonicCore", dependencies: ["SuperSonicTypes"]),
        // The menu-bar app.
        .executableTarget(
            name: "SuperSonic",
            dependencies: ["SuperSonicTypes", "SonicKit", "MacControl", "SonicAudio", "SonicVideo", "SuperSonicCore"]
        ),
        // Headless runner for tests and demos: feeds a WAV or typed text instead of the microphone.
        .executableTarget(
            name: "supersonic-cli",
            dependencies: ["SuperSonicTypes", "SonicKit", "MacControl", "SonicAudio", "SonicVideo", "SuperSonicCore"]
        ),
        // Live check of the voice stream alone.
        .executableTarget(name: "sonic-probe", dependencies: ["SuperSonicTypes", "SonicKit"]),
        .testTarget(name: "SuperSonicTypesTests", dependencies: ["SuperSonicTypes"]),
        .testTarget(name: "SonicKitTests", dependencies: ["SonicKit"]),
        .testTarget(name: "MacControlTests", dependencies: ["MacControl"]),
        .testTarget(name: "SonicAudioTests", dependencies: ["SonicAudio"]),
        .testTarget(name: "SonicVideoTests", dependencies: ["SonicVideo"]),
        .testTarget(name: "SuperSonicCoreTests", dependencies: ["SuperSonicCore"]),
    ],
    swiftLanguageModes: [.v5]
)
