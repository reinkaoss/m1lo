import AIEngine
import Foundation
import MLX
import MLXEmbedders
import MLXLMCommon

/// Search embeddings from a small BERT-style model (bge-small-en-v1.5) in a local folder. No downloads.
/// Each call holds the model gate, so it never runs alongside the language model or the voice.
public actor MLXTextEmbedder {
    /// bge v1.5 expects questions (not passages) to carry this instruction.
    public static let queryPrefix = "Represent this sentence for searching relevant passages: "
    public static let maxTokens = 512
    /// Cosine similarity at or above this counts as relevant. Measured on test questions: relevant passages
    /// scored 0.49 to 0.78, unrelated chat 0.39 to 0.50. Set to favour leaving ordinary chat alone.
    public static let relevanceThreshold: Float = 0.53

    private let directory: URL
    private var container: EmbedderModelContainer?

    public init(directory: URL) { self.directory = directory }

    public static func isModelFolder(_ url: URL) -> Bool {
        let fm = FileManager.default
        return ["config.json", "model.safetensors", "tokenizer.json"].allSatisfy { fm.fileExists(atPath: url.appending(path: $0).path) }
    }

    private func loaded() async throws -> EmbedderModelContainer {
        if let container { return container }
        let c = try await EmbedderModelFactory.shared.loadContainer(from: directory, using: LocalTokenizerLoader())
        container = c
        return c
    }

    public func unload() {
        container = nil
        Memory.clearCache()
    }

    /// One unit-length vector per text.
    public func embed(_ texts: [String], asQuery: Bool) async throws -> [[Float]] {
        guard !texts.isEmpty else { return [] }
        let inputs = asQuery ? texts.map { Self.queryPrefix + $0 } : texts
        await ModelGate.shared.acquire()
        do {
            let container = try await loaded()
            let vectors = try await container.perform { context -> [[Float]] in
                let tokens = inputs.map { Array(context.tokenizer.encode(text: $0, addSpecialTokens: true).prefix(Self.maxTokens)) }
                let longest = tokens.map(\.count).max() ?? 1
                let padded = stacked(tokens.map { MLXArray($0 + Array(repeating: 0, count: longest - $0.count)) })
                let mask = stacked(tokens.map { MLXArray(Array(repeating: true, count: $0.count) + Array(repeating: false, count: longest - $0.count)) })
                let output = context.model(padded, positionIds: nil, tokenTypeIds: MLXArray.zeros(like: padded), attentionMask: mask)
                guard let hidden = output.hiddenStates else { return [] }
                // bge uses the first ([CLS]) token as the sentence vector, scaled to unit length.
                let cls = hidden[0..., 0, 0...]
                let unit = cls / MLX.sqrt(MLX.sum(cls * cls, axis: -1, keepDims: true) + 1e-12)
                unit.eval()
                return unit.asType(.float32).map { $0.asArray(Float.self) }
            }
            await ModelGate.shared.release()
            return vectors
        } catch {
            await ModelGate.shared.release()
            throw error
        }
    }
}
