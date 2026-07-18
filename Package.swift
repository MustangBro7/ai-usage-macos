// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AIUsage",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "AIUsageCore", targets: ["AIUsageCore"]),
        .executable(name: "AIUsage", targets: ["AIUsage"]),
        .executable(name: "AIUsageChecks", targets: ["AIUsageChecks"])
    ],
    targets: [
        .target(
            name: "AIUsageCore",
            path: "Sources/AIUsage",
            exclude: ["main.swift", "Resources"]
        ),
        .executableTarget(
            name: "AIUsage",
            dependencies: ["AIUsageCore"],
            path: "Sources/AIUsage",
            exclude: [
                "AppDelegate.swift", "ClaudeProvider.swift", "CodexProvider.swift", "Diagnose.swift",
                "LoginItem.swift", "MenuController.swift", "MenuViews.swift", "Models.swift",
                "ProviderBrand.swift", "SnapshotCache.swift", "UsageFormatter.swift"
            ],
            sources: ["main.swift"],
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "AIUsageChecks",
            dependencies: ["AIUsageCore"]
        )
    ]
)
