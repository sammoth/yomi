// swift-tools-version: 6.2
import PackageDescription

// Yomi: a personal notes app over one folder of plain files.
//
//   swift run Yomi                     # reopens the last folder, or asks for one
//   swift run Yomi ~/Notes             # opens a folder
//   swift run Yomi Samples             # the example notes library
let package = Package(
    name: "Yomi",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/werk-42/swift-markdown-engine", from: "0.16.0"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.99.6"),
    ],
    targets: [
        // Folder model, scanning, file watching and note text helpers. No views.
        .target(
            name: "YomiCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "Yomi",
            dependencies: [
                "YomiCore",
                .product(name: "MarkdownEngine", package: "swift-markdown-engine"),
                .product(name: "MarkdownEngineCodeBlocks", package: "swift-markdown-engine"),
                .product(name: "MarkdownEngineLatex", package: "swift-markdown-engine"),
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "YomiCoreTests",
            dependencies: ["YomiCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
