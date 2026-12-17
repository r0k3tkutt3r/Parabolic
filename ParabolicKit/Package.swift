// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ParabolicKit",
    platforms: [.macOS(.v26)],
    products: [.library(name: "ParabolicKit", targets: ["ParabolicKit"])],
    targets: [
        .target(name: "ParabolicKit", resources: [.copy("Resources/slash-commands.json")]),
        // Built here for the tests; project.yml builds the same source into the app.
        .executableTarget(name: "parabolic-mcp"),
        .testTarget(name: "ParabolicKitTests", dependencies: ["ParabolicKit", "parabolic-mcp"]),
    ]
)
