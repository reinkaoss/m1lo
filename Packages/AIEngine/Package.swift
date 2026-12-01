// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "AIEngine",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "AIEngine", targets: ["AIEngine"])],
    targets: [
        .target(name: "AIEngine"),
        .testTarget(name: "AIEngineTests", dependencies: ["AIEngine"]),
    ],
    swiftLanguageModes: [.v6]
)
