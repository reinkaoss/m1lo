import MLXLMCommon
import SwiftUI
import Tokenizers

/// Variant C: DePasqualeOrg/swift-tokenizers (no Hub client) adapted to MLXLMCommon.
struct LocalTokenizerLoader: TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        TokenizerAdapter(base: try await AutoTokenizer.from(directory: directory))
    }
}

struct TokenizerAdapter: MLXLMCommon.Tokenizer {
    let base: any Tokenizers.Tokenizer
    func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        (try? base.encode(text: text, textPair: nil, addSpecialTokens: addSpecialTokens)) ?? []
    }
    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        (try? base.decode(tokenIds: tokenIds, skipSpecialTokens: skipSpecialTokens)) ?? ""
    }
    func convertTokenToId(_ token: String) -> Int? { base.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { base.convertIdToToken(id) }
    var bosToken: String? { base.bosToken }
    var eosToken: String? { base.eosToken }
    var unknownToken: String? { base.unknownToken }
    func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?,
                           additionalContext: [String: any Sendable]?) throws -> [Int] {
        try base.applyChatTemplate(messages: messages, chatTemplate: nil, addGenerationPrompt: true, truncation: false,
                                   maxLength: nil, tools: tools, additionalContext: additionalContext)
    }
}

@main struct SpikeApp: App {
    var body: some Scene { WindowGroup { SpikeView(provider: MLXModelProvider(
        directory: URL.applicationSupportDirectory.appending(path: "Models/qwen"), tokenizerLoader: LocalTokenizerLoader())) } }
}
