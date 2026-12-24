// swift-tools-version:5.9
import PackageDescription

var targets: [Target] = [
    .target(name: "CAtomics"),
    .target(name: "EngineCore", dependencies: ["CAtomics"]),
    .testTarget(name: "EngineCoreTests", dependencies: ["EngineCore"]),
]

// Core Audio exists only on macOS. EngineCore also builds and tests on Linux.
#if os(macOS)
targets += [
    .target(name: "AudioIO", dependencies: ["EngineCore"]),
    .executableTarget(
        name: "multiplears",
        dependencies: ["AudioIO", "EngineCore"],
        exclude: ["Info.plist"],
        linkerSettings: [
            // Embeds NSAudioCaptureUsageDescription, which the system audio prompt needs.
            .unsafeFlags([
                "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                "-Xlinker", "__info_plist", "-Xlinker", "Sources/multiplears/Info.plist",
            ])
        ]
    ),
    .executableTarget(name: "MultiplearsApp", dependencies: ["AudioIO", "EngineCore"], exclude: ["Info.plist"]),
]
#endif

let package = Package(
    name: "multiplears",
    platforms: [.macOS("14.4")],
    targets: targets
)
