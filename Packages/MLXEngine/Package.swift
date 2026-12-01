// swift-tools-version:6.2
import PackageDescription

// The on-device model runtime. Kept apart from AIEngine so AIEngine's tests stay fast and MLX-free.
// Versions are pinned exactly: bump deliberately, then re-run `make audit` (see Docs/spikes/phase-4).
let package = Package(
    name: "MLXEngine",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "MLXEngine", targets: ["MLXEngine"])],
    dependencies: [
        .package(path: "../AIEngine"),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.33.0"),
        .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.33.0"),
        // Hub-free tokenizer. Not huggingface/swift-transformers, which links a network client.
        .package(url: "https://github.com/DePasqualeOrg/swift-tokenizers", exact: "0.7.5"),
    ],
    targets: [
        .target(
            name: "MLXEngine",
            dependencies: [
                .product(name: "AIEngine", package: "AIEngine"),
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLXEmbedders", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-tokenizers"),
            ]
        ),
        .testTarget(name: "MLXEngineTests", dependencies: ["MLXEngine"]),
    ],
    swiftLanguageModes: [.v6]
)
