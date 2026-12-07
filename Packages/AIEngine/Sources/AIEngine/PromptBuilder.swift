import Foundation

/// Turns a conversation into what the model sees: Milo's persona plus as much recent history
/// as fits the context window, leaving room for the reply.
public struct PromptBuilder: Sendable {
    /// Total tokens the model may attend to (prompt + reply).
    public var contextTokens: Int
    /// Tokens kept free for the reply. Match `GenerationOptions.maxTokens`.
    public var replyTokens: Int
    /// Chat-template overhead per message (role markers and separators).
    public var perMessageOverhead: Int
    /// Counts tokens. Defaults to a cautious estimate; swap in the real tokenizer when one is loaded.
    public var countTokens: @Sendable (String) -> Int

    public init(contextTokens: Int = 4096, replyTokens: Int = 512, perMessageOverhead: Int = 6,
                countTokens: @escaping @Sendable (String) -> Int = PromptBuilder.estimateTokens) {
        self.contextTokens = contextTokens; self.replyTokens = replyTokens
        self.perMessageOverhead = perMessageOverhead; self.countTokens = countTokens
    }

    /// About 1 token per 3 characters: deliberately pessimistic for English, so trimming errs on the safe side.
    public static let estimateTokens: @Sendable (String) -> Int = { ($0.count + 2) / 3 }

    public static func persona(name: String) -> String {
        """
        You are \(name), the user's personal assistant, running privately on their iPhone. Answer the question that \
        was asked, directly, in one to three sentences unless asked for more. Start with the answer itself: no greeting, \
        no "Ah", and don't say the user's name unless they ask for it. Don't end by offering other help or asking what \
        else they want. If the user corrects you, accept it and use the correction from then on. For a question about \
        the user's own life, rely on what you know about them, and say you don't know it yet if it isn't there. For \
        anything else, answer from your general knowledge. Use British English.
        """
    }

    /// Added only when the user asks what Milo can do, so the model doesn't recite it in every reply.
    public static let abilities = """
        What this app can do besides chatting: set reminders, read and add calendar events (including Google or Outlook \
        calendars added to the iPhone), draft messages for the user to send, open other apps, remember facts about the \
        user, and answer from documents the user adds. Those happen through the app itself, so never say you did one \
        unless the conversation shows it was confirmed.
        """

    public static func asksAboutAbilities(_ text: String) -> Bool {
        text.lowercased().range(of: #"\bwhat (else )?(can|could) you\b|\bwhat are you able\b|\byour (abilities|features|capabilities|skills)\b|\bhow can you help\b|\bwhat do you do\b|\bcan you (do|help|also)\b"#,
                                options: .regularExpression) != nil
    }

    /// Builds the prompt, dropping the oldest messages first. The newest user message is always kept,
    /// shortened from the middle if it alone is too long.
    public func build(name: String, history: [PromptMessage], extraSystem: String = "") -> PromptPackage {
        let extra = extraSystem.trimmingCharacters(in: .whitespacesAndNewlines)
        let system = extra.isEmpty ? Self.persona(name: name) : Self.persona(name: name) + "\n\n" + extra
        var budget = contextTokens - replyTokens - countTokens(system) - perMessageOverhead
        var kept: [PromptMessage] = []
        for message in history.reversed() {
            let cost = countTokens(message.text) + perMessageOverhead
            if cost <= budget {
                kept.append(message); budget -= cost
            } else if kept.isEmpty {
                kept.append(PromptMessage(role: message.role, text: shorten(message.text, toTokens: max(budget - perMessageOverhead, 16))))
                budget = 0
            } else {
                break
            }
        }
        kept.reverse()
        // Start the window on a user turn, as chat templates expect.
        while kept.count > 1, kept.first?.role == .assistant { kept.removeFirst() }
        return PromptPackage(system: system, messages: kept)
    }

    /// Keeps the start and end of an over-long message.
    func shorten(_ text: String, toTokens limit: Int) -> String {
        guard countTokens(text) > limit else { return text }
        var keep = text.count
        while keep > 0, countTokens(String(text.prefix(keep / 2))) * 2 + 2 > limit { keep = keep * 3 / 4 }
        let half = max(keep / 2, 1)
        return String(text.prefix(half)) + " … " + String(text.suffix(half))
    }
}
