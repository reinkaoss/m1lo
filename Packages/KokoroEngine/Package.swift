// swift-tools-version:6.2
import PackageDescription

// Kokoro-82M text-to-speech, fully on device. The three upstream libraries are vendored (copied in) rather
// than depended on, because they pin mlx-swift 0.30.2 and Milo uses 0.33.0. Sources, commits and licences:
// see VENDORED.md and LICENSES/. No networking code; the model is a local file the user copies in.
let package = Package(
    name: "KokoroEngine",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "KokoroEngine", targets: ["KokoroEngine"])],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.33.0"),
    ],
    targets: [
        .target(
            name: "MLXUtilsLibrary",
            dependencies: [.product(name: "MLX", package: "mlx-swift")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "MisakiSwift",
            dependencies: ["MLXUtilsLibrary", .product(name: "MLX", package: "mlx-swift"), .product(name: "MLXNN", package: "mlx-swift")],
            resources: [.copy("MisakiData")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "KokoroSwift",
            dependencies: [
                "MisakiSwift", "MLXUtilsLibrary",
                .product(name: "MLX", package: "mlx-swift"), .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXRandom", package: "mlx-swift"), .product(name: "MLXFFT", package: "mlx-swift"),
            ],
            resources: [.copy("KokoroData")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "KokoroEngine",
            dependencies: ["KokoroSwift", .product(name: "MLX", package: "mlx-swift")]
        ),
        .testTarget(name: "KokoroEngineTests", dependencies: ["KokoroEngine"]),
    ],
    swiftLanguageModes: [.v6]
)
