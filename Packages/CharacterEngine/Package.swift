// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "CharacterEngine",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "CharacterEngine", targets: ["CharacterEngine"])],
    targets: [
        .target(
            name: "CharacterEngine",
            // .copy keeps the folder byte-for-byte: no PNG compression or smoothing.
            resources: [.copy("CharacterAssets")]
        ),
        .testTarget(name: "CharacterEngineTests", dependencies: ["CharacterEngine"]),
    ],
    swiftLanguageModes: [.v6]
)
