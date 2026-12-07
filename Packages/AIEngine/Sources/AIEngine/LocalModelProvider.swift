import Foundation

/// One turn of conversation as the model sees it.
public struct PromptMessage: Sendable, Hashable {
    public enum Role: String, Sendable { case system, user, assistant }
    public var role: Role
    public var text: String
    public init(role: Role, text: String) { self.role = role; self.text = text }
}

/// Everything a provider needs to answer: a persona and the conversation window.
public struct PromptPackage: Sendable, Hashable {
    public var system: String
    public var messages: [PromptMessage]
    public init(system: String, messages: [PromptMessage]) { self.system = system; self.messages = messages }
    public var lastUserText: String? { messages.last { $0.role == .user }?.text }
}

public struct GenerationOptions: Sendable, Hashable {
    public var maxTokens: Int
    public var temperature: Double
    public var stopSequences: [String]
    /// Sampling: how much of the probability mass and how many candidates are considered per token.
    public var topP: Double
    public var topK: Int
    /// Discourages words already present. Too high and the model avoids repeating facts it was given.
    public var presencePenalty: Double
    public init(maxTokens: Int = 512, temperature: Double = 0.7, stopSequences: [String] = [],
                topP: Double = 0.8, topK: Int = 20, presencePenalty: Double = 1.5) {
        self.maxTokens = maxTokens; self.temperature = temperature; self.stopSequences = stopSequences
        self.topP = topP; self.topK = topK; self.presencePenalty = presencePenalty
    }
}

public enum FinishReason: String, Sendable, Hashable { case completed, maxTokens, stopSequence, cancelled }

/// Measurements for one reply, for the model manager's diagnostics.
public struct GenerationStats: Sendable, Hashable {
    public var promptTokens: Int
    public var generatedTokens: Int
    /// Seconds spent reading the prompt before the first token.
    public var promptSeconds: Double
    /// Seconds spent generating after the first token.
    public var generateSeconds: Double
    /// Peak memory the runtime reported, in bytes, if it tracks it.
    public var peakMemoryBytes: Int?

    public init(promptTokens: Int, generatedTokens: Int, promptSeconds: Double, generateSeconds: Double, peakMemoryBytes: Int? = nil) {
        self.promptTokens = promptTokens; self.generatedTokens = generatedTokens
        self.promptSeconds = promptSeconds; self.generateSeconds = generateSeconds; self.peakMemoryBytes = peakMemoryBytes
    }

    public var tokensPerSecond: Double { generateSeconds > 0 ? Double(generatedTokens) / generateSeconds : 0 }
}

public enum GenerationEvent: Sendable, Hashable {
    /// A piece of text to append. May be a word, part of a word, or punctuation.
    case token(String)
    /// Measurements, sent just before `.finished` when the provider has them.
    case stats(GenerationStats)
    /// Always the last event of a stream that didn't throw.
    case finished(FinishReason)
}

public enum ModelStatus: Sendable, Hashable {
    case unavailable(String)
    case loading
    case ready
    case busy
}

/// Anything that can generate a reply on this device. The UI talks only to this,
/// so the Phase 4 model drops in without UI changes.
///
/// Contract:
/// - One generation at a time; starting a new one cancels the previous one.
/// - Ending iteration of the stream (or cancelling the consuming task) stops generation.
/// - `cancel()` ends the current stream with `.finished(.cancelled)`.
public protocol LocalModelProvider: Sendable {
    func generate(prompt: PromptPackage, options: GenerationOptions) -> AsyncThrowingStream<GenerationEvent, Error>
    func cancel() async
    /// A fresh stream per access; it starts with the current status.
    var status: AsyncStream<ModelStatus> { get }
}
