// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BrattyCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "BrattyTranscript", targets: ["BrattyTranscript"]),
        .library(name: "BrattyHooks", targets: ["BrattyHooks"]),
        .library(name: "BrattySessions", targets: ["BrattySessions"]),
        .library(name: "BrattyAgents", targets: ["BrattyAgents"]),
    ],
    targets: [
        // PrivateFile alone, so bratty-hook (settings.json writes) doesn't link the transcript code.
        .target(name: "BrattyPrivateFile"),
        .target(name: "BrattyTranscript", dependencies: ["BrattyPrivateFile"], exclude: ["FORMAT.md"]),
        .target(name: "BrattyHooks", dependencies: ["BrattyPrivateFile"]),
        .executableTarget(name: "bratty-transcript", dependencies: ["BrattyTranscript"]),
        .executableTarget(name: "bratty-hook", dependencies: ["BrattyHooks"]),
        .testTarget(name: "BrattyTranscriptTests", dependencies: ["BrattyTranscript"], resources: [.copy("Fixtures")]),
        .testTarget(name: "BrattyHooksTests", dependencies: ["BrattyHooks", "BrattyPrivateFile"]),
        .target(name: "BrattySessions", dependencies: ["BrattyTranscript"], linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(name: "BrattySessionsTests", dependencies: ["BrattySessions"]),
        // Agent inventory (settings, MCP names, plugins, agents, skills, hook events) and CLI argv.
        .target(name: "BrattyAgents", dependencies: ["BrattyPrivateFile", "BrattyHooks"]),
        .testTarget(name: "BrattyAgentsTests", dependencies: ["BrattyAgents"]),
    ]
)
