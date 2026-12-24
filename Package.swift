// swift-tools-version: 6.2
import Foundation
import PackageDescription

// Yomi: a personal notes app over one folder of plain files.
//
//   swift run Yomi                     # reopens the last folder, or asks for one
//   swift run Yomi ~/Notes             # opens a folder
//   make app                           # builds build/Yomi.app
//
// First build Ghostty's core (needs Zig 0.17+), scripts/build-ghostty.sh,
// and the diagram editor's page (needs Node 22+), scripts/build-archyne.sh
let package = Package(
    name: "Yomi",
    platforms: [.macOS(.v26)],
    dependencies: [
        // The Markdown editor; see Vendor/swift-markdown-engine/YOMI.md.
        .package(path: "Vendor/swift-markdown-engine"),
        // Tabs and split panes; see Vendor/bonsplit/YOMI.md.
        .package(path: "Vendor/bonsplit"),
    ],
    targets: [
        // Folder model, scanning, file watching and note text helpers. No views.
        .target(
            name: "YomiCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The `yomi` command, which has the running app open notes and such.
        // scripts/install-cli.sh links it as that.
        .executableTarget(
            name: "yomi-cli",
            dependencies: ["YomiCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "Yomi",
            dependencies: [
                "YomiCore",
                .product(name: "MarkdownEngine", package: "swift-markdown-engine"),
                .product(name: "MarkdownEngineCodeBlocks", package: "swift-markdown-engine"),
                .product(name: "MarkdownEngineLatex", package: "swift-markdown-engine"),
                .product(name: "Bonsplit", package: "bonsplit"),
                "GhosttyUI",
                "DiagramEditor",
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The diagram editor's page, built from Vendor/archyne by
        // scripts/build-archyne.sh; see Vendor/archyne/YOMI.md.
        .target(
            name: "DiagramEditor",
            path: "Vendor/archyne/page",
            resources: [.copy("dist")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Ghostty's core (terminal emulation, Metal renderer, PTY, input),
        // built from Vendor/ghostty by scripts/build-ghostty.sh.
        .binaryTarget(
            name: "GhosttyKit",
            path: "Vendor/ghostty/macos/GhosttyKit.xcframework"
        ),
        // Ghostty's Objective-C helpers (exception-safe window calls, a
        // vibrant layer), which its Swift code calls into.
        .target(
            name: "GhosttyObjC",
            path: "Vendor/ghostty/macos/Sources/Helpers",
            sources: ["ObjCExceptionCatcher.m", "VibrantLayer.m"],
            publicHeadersPath: "."
        ),
        // Ghostty's own macOS Swift code (app wrapper, terminal view with its
        // key, IME and mouse handling), compiled in place from the vendored
        // tree, plus Yomi's stand-ins for the parts of Ghostty's app it calls
        // into (Vendor/ghostty/macos/Sources/Yomi).
        .target(
            name: "GhosttyUI",
            dependencies: ["GhosttyKit", "GhosttyObjC"],
            path: "Vendor/ghostty/macos/Sources",
            exclude: ["Helpers/ObjCExceptionCatcher.h", "Helpers/ObjCExceptionCatcher.m",
                      "Helpers/VibrantLayer.h", "Helpers/VibrantLayer.m"],
            sources: ["Ghostty", "Helpers", "Yomi",
                      // Setting types that Ghostty.Config reads.
                      "Features/QuickTerminal/QuickTerminalPosition.swift",
                      "Features/QuickTerminal/QuickTerminalScreen.swift",
                      "Features/QuickTerminal/QuickTerminalSize.swift",
                      "Features/QuickTerminal/QuickTerminalSpaceBehavior.swift",
                      // Split-pane data structure, referenced by focus helpers.
                      "Features/Splits/SplitTree.swift",
                      // SwiftUI split view, used by the terminal inspector.
                      "Features/Splits/SplitView.swift",
                      "Features/Splits/SplitView.Divider.swift",
                      // Secure keyboard entry for password prompts.
                      "Features/Secure Input"],
            // Ghostty's Xcode project: Swift 5 mode with /regex/ literals.
            swiftSettings: [.swiftLanguageMode(.v5), .enableUpcomingFeature("BareSlashRegexLiterals")],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedFramework("Carbon"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("IOSurface"),
                .linkedFramework("CoreText"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .testTarget(
            name: "YomiCoreTests",
            dependencies: ["YomiCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Of the app itself, so they need all that it does.
        .testTarget(
            name: "YomiTests",
            dependencies: ["Yomi", "YomiCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)

// Only what the tests need, without building Ghostty's core first:
//
//   YOMI_CORE_ONLY=1 swift test
if ProcessInfo.processInfo.environment["YOMI_CORE_ONLY"] != nil {
    package.targets.removeAll { !["YomiCore", "yomi-cli", "YomiCoreTests"].contains($0.name) }
}
