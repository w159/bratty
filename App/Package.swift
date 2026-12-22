// swift-tools-version: 6.2
import PackageDescription

// libghostty is a static library that pulls in these system frameworks.
// The list mirrors what Ghostty's own macOS Xcode target links (explicitly or
// via Swift auto-linking), plus libc++ (`-lstdc++` in Ghostty.xcodeproj).
let ghosttyLinker: [LinkerSetting] = [
    .linkedFramework("AppKit"),
    .linkedFramework("Carbon"),
    .linkedFramework("CoreGraphics"),
    .linkedFramework("CoreText"),
    .linkedFramework("CoreVideo"),
    .linkedFramework("Foundation"),
    .linkedFramework("IOSurface"),
    .linkedFramework("Metal"),
    .linkedFramework("MetalKit"),
    .linkedFramework("QuartzCore"),
    .linkedFramework("UniformTypeIdentifiers"),
    .linkedLibrary("c++"),
]

let package = Package(
    name: "bratty",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "bratty", targets: ["bratty"]),
        .executable(name: "bratty-cli", targets: ["bratty-cli"]),
        .executable(name: "bratty-imetest", targets: ["bratty-imetest"]),
        .executable(name: "bratty-apptest", targets: ["bratty-apptest"]),
    ],
    dependencies: [
        // Agent-awareness libraries (hooks socket, state machine, installer).
        .package(path: "../Core"),
    ],
    targets: [
        // Symlink to vendor/ghostty/macos/GhosttyKit.xcframework (built from
        // ghostty-org/ghostty ff23824).
        .binaryTarget(name: "GhosttyKit", path: "Frameworks/GhosttyKit.xcframework"),
        .target(
            name: "BrattyTerminal",
            dependencies: ["GhosttyKit"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: ghosttyLinker
        ),
        // Design tokens (design/Tokens.swift is a symlink to this file).
        .target(name: "BrattyTokens", swiftSettings: [.swiftLanguageMode(.v6)]),
        // Window, sidebar, workspaces/splits, agent awareness, persistence, CLI socket.
        .target(
            name: "BrattyUI",
            dependencies: ["BrattyTerminal", "BrattyTokens", "GhosttyKit",
                           .product(name: "BrattyHooks", package: "Core"),
                           .product(name: "BrattyTranscript", package: "Core"),
                           .product(name: "BrattySessions", package: "Core"),
                           .product(name: "BrattyAgents", package: "Core"),
                           .product(name: "BrattyProjects", package: "Core"),
                           .product(name: "BrattyPrivateFile", package: "Core"),
                           .product(name: "BrattyWorkspace", package: "Core"),
                           .product(name: "BrattyInspect", package: "Core")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "bratty",
            dependencies: ["BrattyUI", "BrattyTerminal", "GhosttyKit",
                           .product(name: "BrattyHooks", package: "Core")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // `bratty` command-line client (bundled as Contents/Resources/bin/bratty).
        .executableTarget(name: "bratty-cli", swiftSettings: [.swiftLanguageMode(.v6)]),
        // Headless app test harness (workspaces, splits, focus, persistence, hooks, CLI).
        .executableTarget(
            name: "bratty-apptest",
            dependencies: ["BrattyUI", "BrattyTerminal", "BrattyTokens", "GhosttyKit",
                           .product(name: "BrattyHooks", package: "Core"),
                           .product(name: "BrattyTranscript", package: "Core"),
                           .product(name: "BrattySessions", package: "Core"),
                           .product(name: "BrattyAgents", package: "Core"),
                           .product(name: "BrattyProjects", package: "Core"),
                           .product(name: "BrattyInspect", package: "Core"),
                           .product(name: "BrattyWorkspace", package: "Core")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "bratty-imetest",
            dependencies: ["BrattyTerminal", "BrattyUI", "GhosttyKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
