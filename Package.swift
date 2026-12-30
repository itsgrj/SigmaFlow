// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SigmaFlow",
    platforms: [.macOS(.v26)],
    products: [
        // The MediaRemote bridge that /usr/bin/perl loads at runtime (Core/MediaPauser.swift).
        // A dynamic library on purpose: the app never links it, perl dlopen()s it.
        .library(name: "SigmaFlowMediaHost", type: .dynamic, targets: ["SigmaFlowMediaHost"]),
    ],
    dependencies: [
        // Parakeet TDT as CoreML on the Neural Engine. Optional at runtime — Apple's
        // SpeechTranscriber remains the default and needs no dependency at all.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.15.6"),
        // Gemma 4 E2B describes conversation photos (Search/PictureDescriber.swift). Pinned
        // exactly: mlx-swift 0.32.3 is MLX 0.32.2, and the app loads that version's prebuilt
        // GPU kernels at runtime, since SwiftPM on the command line cannot build them.
        .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.32.3"),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.32.3"),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.3.0"),
        // Updates from GitHub releases (Support/Updates.swift). A prebuilt framework that the
        // Makefile copies into Contents/Frameworks and signs before the app.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.7.0"),
    ],
    targets: [
        // Plain C, no dependencies. Hosted inside /usr/bin/perl because MediaRemote only
        // answers Apple-signed processes since macOS 15.4 — see the file header.
        .target(
            name: "SigmaFlowMediaHost",
            path: "Sources/SigmaFlowMediaHost"
        ),
        // The dictionary is its own target so it can be tested directly. It is platform-neutral
        // on purpose: CI runs its vectors on a runner that cannot build the app target.
        .target(
            name: "SigmaFlowDictionary",
            path: "Sources/SigmaFlowDictionary",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // Telegram's TinyASR (Apache 2.0), patched and prebuilt: Vendor/TinyASR/README.md says
        // from which commit, what the patches fix and how Tools/build-tinyasr.sh rebuilds it.
        // Plain static Rust with a C API; the TinyASR dictation engine links it.
        .binaryTarget(name: "CTinyASR", path: "Vendor/TinyASR/TinyASR.xcframework"),
        // Jakub Antalik's thinking orbs (MIT), copied in from libraries.dev at a fixed commit;
        // Sources/ThinkingOrbsKit/README.md says from where and why it is not a dependency.
        // The live notes card's Tamil line uses it.
        .target(
            name: "ThinkingOrbsKit",
            path: "Sources/ThinkingOrbsKit",
            exclude: ["LICENSE", "README.md"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "SigmaFlow",
            dependencies: [
                "SigmaFlowDictionary",
                "ThinkingOrbsKit",
                "CTinyASR",
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXVLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/SigmaFlow",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            // Sparkle.framework sits in Contents/Frameworks of the bundle the Makefile builds.
            // Weak, so a framework the system refuses to load costs updates, never the app
            // (Support/Updates.swift checks before touching it).
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                    "-Xlinker", "-weak_framework", "-Xlinker", "Sparkle",
                ])
            ]
        ),
        // The MCP helper Claude Desktop launches. Its own executable on purpose: it runs
        // headless, speaks JSON-RPC on stdio, and depends on no AppKit and no FluidAudio.
        .executableTarget(
            name: "SigmaFlowMCP",
            path: "Sources/SigmaFlowMCP",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // The helper a browser starts for SigmaFlow's extension (native messaging). A relay
        // between the extension's stdio and the app's socket; Foundation only.
        .executableTarget(
            name: "SigmaFlowBrowserHost",
            path: "Sources/SigmaFlowBrowserHost",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "SigmaFlowDictionaryTests",
            dependencies: ["SigmaFlowDictionary"],
            path: "Tests/SigmaFlowDictionaryTests",
            resources: [.copy("dictionary-test-vectors.json")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
