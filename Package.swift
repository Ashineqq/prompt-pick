// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PromptPick",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PromptPick", targets: ["PromptPickApp"]),
        .library(name: "PromptPickCore", targets: ["PromptPickCore"]),
    ],
    targets: [
        .target(
            name: "PromptPickCore",
            path: "Sources/PromptPickCore"
        ),
        .executableTarget(
            name: "PromptPickApp",
            dependencies: ["PromptPickCore"],
            path: "Sources/PromptPickApp"
        ),
        // CommandLineTools has no XCTest; tests are a plain executable: `swift run PromptPickCoreTests`.
        .executableTarget(
            name: "PromptPickCoreTests",
            dependencies: ["PromptPickCore"],
            path: "Tests/PromptPickCoreTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
