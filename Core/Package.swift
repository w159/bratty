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
        .library(name: "BrattyProjects", targets: ["BrattyProjects"]),
        .library(name: "BrattyInspect", targets: ["BrattyInspect"]),
        .library(name: "BrattyPrivateFile", targets: ["BrattyPrivateFile"]),
        .library(name: "BrattyWorkspace", targets: ["BrattyWorkspace"]),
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
        // Repos (git), token usage from agent transcripts, and the owner's tasks.
        .target(name: "BrattyProjects", dependencies: ["BrattyPrivateFile"]),
        .testTarget(name: "BrattyProjectsTests", dependencies: ["BrattyProjects"]),
        // What the session sidebar shows about one agent session.
        .target(name: "BrattyInspect", dependencies: ["BrattyAgents"]),
        .testTarget(name: "BrattyInspectTests", dependencies: ["BrattyInspect"]),
        // Processes, tmux, local files, changes and the project board (no UI).
        .target(name: "BrattyWorkspace", dependencies: ["BrattyProjects", "BrattyPrivateFile"]),
        .testTarget(name: "BrattyWorkspaceTests", dependencies: ["BrattyWorkspace"]),
    ]
)
