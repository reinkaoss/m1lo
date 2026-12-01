import Foundation
import MLXLLM

/// What a model folder contains, checked before copying or loading it.
public struct ModelFolderInfo: Sendable, Hashable {
    public var modelType: String
    public var quantizationBits: Int?
    public var weightsBytes: Int
    public var totalBytes: Int
    public var files: [String]
}

public enum ModelFolderError: Error, LocalizedError, Equatable {
    case missing(String)
    case unreadableConfig
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .missing(let f): "This folder isn't a complete model: \(f) is missing. Pick the folder that contains config.json, the .safetensors weights and tokenizer.json."
        case .unreadableConfig: "This folder's config.json can't be read."
        case .unsupported(let t): "Milo can't run this kind of model (\u{201C}\(t)\u{201D}). Try an MLX build of Qwen3.5, Gemma or Llama."
        }
    }
}

public enum ModelFolder {
    /// Reads a config.json and checks MLX can run its model type. Returns the type and quantisation bits.
    public static func checkConfig(_ data: Data) async throws -> (modelType: String, quantizationBits: Int?) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["model_type"] as? String else { throw ModelFolderError.unreadableConfig }
        guard await LLMTypeRegistry.shared.contains(type) else { throw ModelFolderError.unsupported(type) }
        return (type, (json["quantization"] as? [String: Any])?["bits"] as? Int)
    }

    /// Validates a folder without loading anything. Safe to call on a folder outside the sandbox.
    public static func inspect(_ directory: URL) async throws -> ModelFolderInfo {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        for required in ["config.json", "tokenizer.json"] where !names.contains(required) { throw ModelFolderError.missing(required) }
        let weights = names.filter { $0.hasSuffix(".safetensors") }
        guard !weights.isEmpty else { throw ModelFolderError.missing("the .safetensors weights") }

        guard let data = try? Data(contentsOf: directory.appending(path: "config.json")) else { throw ModelFolderError.unreadableConfig }
        let (type, quant) = try await checkConfig(data)

        func size(_ name: String) -> Int {
            ((try? fm.attributesOfItem(atPath: directory.appending(path: name).path))?[.size] as? Int) ?? 0
        }
        return ModelFolderInfo(modelType: type, quantizationBits: quant,
                               weightsBytes: weights.map(size).reduce(0, +),
                               totalBytes: names.map(size).reduce(0, +), files: names)
    }
}
