// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ClaudeUsageNotch",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .executableTarget(
            name: "ClaudeUsageNotch",
            path: "Sources/ClaudeUsageNotch"
        )
    ]
)
