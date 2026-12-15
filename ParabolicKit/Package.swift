// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ParabolicKit",
    platforms: [.macOS(.v26)],
    products: [.library(name: "ParabolicKit", targets: ["ParabolicKit"])],
    targets: [
        .target(name: "ParabolicKit", resources: [.copy("Resources/slash-commands.json")]),
        .testTarget(name: "ParabolicKitTests", dependencies: ["ParabolicKit"]),
    ]
)
