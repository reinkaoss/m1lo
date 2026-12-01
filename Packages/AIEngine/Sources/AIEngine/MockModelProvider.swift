import Foundation

public struct MockModelError: Error, LocalizedError, Equatable {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A fake model that streams canned replies with realistic timing.
///
/// Test hooks, typed as a chat message:
/// - contains "long": a long multi-paragraph reply (for scrolling and stop tests)
/// - contains "fail": throws partway through (for retry tests)
public actor MockModelProvider: LocalModelProvider {
    public struct Timing: Sendable {
        /// Seconds before the first token ("thinking").
        public var firstToken: ClosedRange<Double>
        /// Seconds between tokens.
        public var perToken: ClosedRange<Double>
        public init(firstToken: ClosedRange<Double>, perToken: ClosedRange<Double>) {
            self.firstToken = firstToken; self.perToken = perToken
        }
        public static let realistic = Timing(firstToken: 0.7...1.4, perToken: 0.025...0.07)
        public static let instant = Timing(firstToken: 0...0, perToken: 0...0)
    }

    private let timing: Timing
    private var generation = 0
    private var current = ModelStatus.ready
    private var observers: [UUID: AsyncStream<ModelStatus>.Continuation] = [:]

    public init(timing: Timing = .realistic) { self.timing = timing }

    // MARK: LocalModelProvider

    public nonisolated func generate(prompt: PromptPackage, options: GenerationOptions) -> AsyncThrowingStream<GenerationEvent, Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: GenerationEvent.self)
        let task = Task { await self.run(prompt: prompt, options: options, into: continuation) }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    public func cancel() { generation += 1 }

    public nonisolated var status: AsyncStream<ModelStatus> {
        AsyncStream { continuation in
            let id = UUID()
            Task { await self.observe(id, continuation) }
            continuation.onTermination = { _ in Task { await self.stopObserving(id) } }
        }
    }

    // MARK: Generation

    private func run(prompt: PromptPackage, options: GenerationOptions,
                     into out: AsyncThrowingStream<GenerationEvent, Error>.Continuation) async {
        generation += 1
        let mine = generation
        set(.busy)
        defer { if generation == mine || current == .busy { set(.ready) } }

        let input = prompt.lastUserText ?? ""
        let reply = Self.reply(to: input)
        let failAfter = input.localizedCaseInsensitiveContains("fail") ? 6 : nil

        func stillWanted() -> Bool { generation == mine && !Task.isCancelled }

        do {
            try await pause(timing.firstToken)
            var text = ""
            var count = 0
            for token in Self.tokens(reply) {
                guard stillWanted() else { out.yield(.finished(.cancelled)); out.finish(); return }
                if let failAfter, count == failAfter {
                    out.finish(throwing: MockModelError(message: "The mock model failed on purpose (your message contained \u{201C}fail\u{201D})."))
                    return
                }
                if count >= options.maxTokens { out.yield(.finished(.maxTokens)); out.finish(); return }
                text += token
                if let stop = options.stopSequences.first(where: { text.contains($0) }) {
                    // Emit only the part of this token that comes before the stop sequence.
                    let before = text.components(separatedBy: stop)[0]
                    let emitted = text.count - token.count
                    if before.count > emitted { out.yield(.token(String(before.dropFirst(emitted)))) }
                    out.yield(.finished(.stopSequence)); out.finish(); return
                }
                out.yield(.token(token))
                count += 1
                try await pause(timing.perToken)
            }
            out.yield(.stats(GenerationStats(promptTokens: prompt.messages.reduce(0) { $0 + $1.text.count / 4 },
                                             generatedTokens: count, promptSeconds: 0, generateSeconds: Double(count) * 0.045)))
            out.yield(.finished(stillWanted() ? .completed : .cancelled))
            out.finish()
        } catch {
            // Sleep throws only on cancellation.
            out.yield(.finished(.cancelled))
            out.finish()
        }
    }

    private func pause(_ range: ClosedRange<Double>) async throws {
        let s = Double.random(in: range)
        if s > 0 { try await Task.sleep(for: .seconds(s)) } else { await Task.yield() }
    }

    // MARK: Status

    private func set(_ s: ModelStatus) {
        current = s
        for c in observers.values { c.yield(s) }
    }
    private func observe(_ id: UUID, _ c: AsyncStream<ModelStatus>.Continuation) {
        observers[id] = c
        c.yield(current)
    }
    private func stopObserving(_ id: UUID) { observers[id] = nil }

    // MARK: Canned text

    static let replies = [
        "Hi! I'm only pretending to think right now. A real brain arrives in Phase 4, but I can already chat back.",
        "Ooh, tell me more. I'm all ears, even though I don't technically have any.",
        "That sounds important. Once I can really understand you, I'll remember things like that.",
        "I like that idea! Small steps are still steps.",
        "Hmm, let me think… okay, I can't really think yet. But I'm listening, and everything stays on your phone.",
        "You're doing better than you think. Want to talk it through?",
    ]

    static let long = (1...6).map { i in
        "Paragraph \(i). This is a long reply so you can test scrolling, stopping halfway and retrying. "
            + "Every word arrives one at a time, the way a real on-device model streams its answer, "
            + "and you can tap stop at any moment without losing what has already appeared."
    }.joined(separator: "\n\n")

    /// Deterministic: the same message always gets the same reply.
    static func reply(to input: String) -> String {
        if input.localizedCaseInsensitiveContains("long") { return long }
        var h: UInt64 = 0xcbf29ce484222325
        for b in input.lowercased().utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return replies[Int(h % UInt64(replies.count))]
    }

    /// Splits text into word-sized tokens, keeping spaces and newlines attached.
    static func tokens(_ text: String) -> [String] {
        var out: [String] = []
        var word = ""
        for ch in text {
            word.append(ch)
            if ch == " " || ch == "\n" { out.append(word); word = "" }
        }
        if !word.isEmpty { out.append(word) }
        return out
    }
}
