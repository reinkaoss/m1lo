import AIEngine
import CharacterEngine
import Foundation
import Observation

/// What a feature adds to the prompt for one turn.
struct PromptAddition: Sendable {
    var system = ""
    var context = MessageContext()
    /// Saved facts about the user, repeated beside a question about them (see MemoryPrompts.question).
    var userFacts: [String] = []
}

/// A feature answering a message itself, without the model (e.g. "remember that…").
struct Interception: Sendable {
    var reply: String
    var context: MessageContext?
}

/// One conversation's messages, plus the in-flight reply.
///
/// Invariants, whatever the user does:
/// - At most one turn is in progress.
/// - A reply that ends in any way is saved with a final state (complete, stopped or failed), never left as streaming.
/// - A reply stopped before its first word is removed, not left empty.
@MainActor @Observable
final class ChatStore {
    enum Phase: Equatable { case idle, waiting, streaming }

    private(set) var conversation: Conversation?
    private(set) var messages: [ChatMessage] = []
    private(set) var phase = Phase.idle
    /// Last storage error, shown as an alert.
    var problem: String?
    /// Text handed over from Siri or the share sheet. The chat screen sends it (or, if `pendingIsDraft`, puts it in the box).
    var pendingQuestion: String?
    var pendingIsDraft = false
    /// Overrides Milo's resting expression, e.g. a mood from Phase 11.
    var restingExpression: CharacterExpression = .idle

    /// How Milo should look right now.
    var expression: CharacterExpression {
        switch phase {
        case .waiting: .thinking
        case .streaming: .talking
        case .idle: messages.last?.state == .failed ? .sad : restingExpression
        }
    }

    var personaName = "Milo"
    /// Measured against the real model: a lower temperature and a light presence penalty keep it to the facts it is given.
    let options = GenerationOptions(maxTokens: 512, temperature: 0.3, presencePenalty: 0.6)
    /// Fits the conversation into the model's context window, leaving room for the reply.
    var promptBuilder = PromptBuilder(contextTokens: 4096, replyTokens: 512)
    /// Measurements from the most recent reply, for diagnostics.
    private(set) var lastStats: GenerationStats?

    // MARK: Feature hooks

    /// Tried first. Return a reply to skip the model.
    var interceptor: (@MainActor (_ userText: String, _ chat: ChatStore) async -> Interception?)?
    /// Extra context for the model (memories, documents, mood).
    var promptAddition: (@MainActor (_ userText: String, _ chat: ChatStore) async -> PromptAddition)?
    /// Called after a reply completes normally.
    var afterReply: (@MainActor (_ userText: String, _ reply: ChatMessage) -> Void)?
    /// Called before any turn starts, so background model work (memory extraction) can make way.
    var willStartTurn: (@MainActor () -> Void)?
    /// Performs or dismisses an action card. Returns the card's new status.
    var cardHandler: (@MainActor (_ card: ActionCard, _ accept: Bool) async -> (ActionCard.Status, String?))?

    private let db: AppDatabase?
    private let provider: any LocalModelProvider
    private var generation: Task<Void, Never>?
    /// The turn or reply in progress. Late events from an older one never touch the phase.
    private var activeReply: UUID?
    private var lastSave = Date.distantPast
    private static let saveInterval: TimeInterval = 0.3

    init(db: AppDatabase?, provider: any LocalModelProvider) {
        self.db = db
        self.provider = provider
        reload()
    }

    // MARK: Loading

    /// Opens the most recent conversation (or none). Call after a restore.
    func reload() {
        stopImmediately()
        guard let db else { return }
        do {
            try db.recoverInterruptedReplies()
            if let latest = try db.conversations().first { try open(latest.id) } else { conversation = nil; messages = [] }
        } catch { problem = error.localizedDescription }
    }

    func open(_ id: UUID) throws {
        guard let db else { return }
        stopImmediately()
        conversation = try db.conversations().first { $0.id == id }
        messages = conversation == nil ? [] : try db.messages(in: id)
    }

    /// A conversation left alone this long is over: coming back starts a new one, so the model isn't
    /// steered by (or copying from) an old exchange. The old one stays in the conversations list.
    static let staleAfter: TimeInterval = 30 * 60

    func startFreshIfStale(now: Date = .now) {
        guard phase == .idle, let last = messages.last, now.timeIntervalSince(last.createdAt) > Self.staleAfter else { return }
        startNewConversation()
    }

    func startNewConversation() {
        stopImmediately()
        conversation = nil   // created lazily on first send, so empty chats don't pile up
        messages = []
    }

    func allConversations() -> [Conversation] { (try? db?.conversations()) ?? [] }

    func deleteConversation(_ id: UUID) {
        do {
            try db?.deleteConversation(id)
            if conversation?.id == id { startNewConversation() }
        } catch { problem = error.localizedDescription }
    }

    // MARK: Sending

    var canSend: Bool { phase == .idle && db != nil }

    func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, canSend, let db else { return }
        do {
            var convo = try conversation ?? db.createConversation()
            if convo.title == Conversation.untitled {
                convo.title = Self.title(from: text)
                try db.renameConversation(convo.id, to: convo.title)
            }
            conversation = convo
            messages.append(try db.appendMessage(to: convo.id, role: .user, text: text, state: .complete))
            beginTurn(userText: text, allowIntercept: true)
        } catch { problem = error.localizedDescription }
    }

    /// Something Milo says unprompted, such as what he learned from a document. Only while nothing else is happening.
    func post(_ text: String, context: MessageContext? = nil) {
        guard phase == .idle, let db else { return }
        do {
            let convo = try conversation ?? db.createConversation()
            conversation = convo
            messages.append(try db.appendMessage(to: convo.id, role: .assistant, text: text, state: .complete, context: context))
        } catch { problem = error.localizedDescription }
    }

    /// Replaces the last reply with a fresh one from the model.
    func retry() {
        guard phase == .idle, let db, let last = messages.last, last.role == .assistant, last.state.canRetry else { return }
        do {
            try db.deleteMessage(last.id)
            messages.removeLast()
            beginTurn(userText: messages.last { $0.role == .user }?.text ?? "", allowIntercept: false)
        } catch { problem = error.localizedDescription }
    }

    var canRetry: Bool {
        phase == .idle && messages.last.map { $0.role == .assistant && $0.state.canRetry && $0.context?.card == nil } == true
    }

    private func beginTurn(userText: String, allowIntercept: Bool) {
        willStartTurn?()
        let turn = UUID()
        activeReply = turn
        phase = .waiting
        generation = Task { await self.runTurn(turn, userText: userText, allowIntercept: allowIntercept) }
    }

    private func runTurn(_ turn: UUID, userText: String, allowIntercept: Bool) async {
        guard let db, let convo = conversation else { return endTurn(turn) }
        if allowIntercept, let interceptor, let result = await interceptor(userText, self) {
            guard activeReply == turn, !Task.isCancelled else { return endTurn(turn) }
            do {
                messages.append(try db.appendMessage(to: convo.id, role: .assistant, text: result.reply, state: .complete,
                                                     context: result.context))
            } catch { problem = error.localizedDescription }
            return endTurn(turn)
        }
        let addition = await promptAddition?(userText, self) ?? PromptAddition()
        guard activeReply == turn, !Task.isCancelled else { return endTurn(turn) }

        var history = Self.promptHistory(messages)
        if let i = history.lastIndex(where: { $0.role == .user }) {
            history[i].text = MemoryPrompts.question(history[i].text, facts: addition.userFacts)
        }
        let prompt = promptBuilder.build(name: personaName, history: history, extraSystem: addition.system)
        let placeholder: ChatMessage
        do {
            placeholder = try db.appendMessage(to: convo.id, role: .assistant, text: "", state: .streaming,
                                               context: addition.context.isEmpty ? nil : addition.context)
        } catch { problem = error.localizedDescription; return endTurn(turn) }
        messages.append(placeholder)
        activeReply = placeholder.id
        await consume(provider.generate(prompt: prompt, options: options), into: placeholder.id)
        if let done = messages.last(where: { $0.id == placeholder.id }), done.state == .complete {
            afterReply?(userText, done)
        }
    }

    private func endTurn(_ turn: UUID) {
        if activeReply == turn { phase = .idle; generation = nil; activeReply = nil }
    }

    private func consume(_ stream: AsyncThrowingStream<GenerationEvent, Error>, into id: UUID) async {
        var reason = FinishReason.completed
        do {
            loop: for try await event in stream {
                switch event {
                case .token(let t):
                    if activeReply == id { phase = .streaming }
                    appendLocally(t, to: id)
                    saveProgress(id)
                case .stats(let stats):
                    lastStats = stats
                case .finished(let r):
                    reason = r
                    break loop
                }
            }
            if Task.isCancelled { reason = .cancelled }
            finish(id, state: reason == .cancelled ? .stopped : .complete)
        } catch {
            finish(id, state: Task.isCancelled ? .stopped : .failed,
                   errorText: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    // MARK: Action cards

    func respond(to card: ActionCard, in messageID: UUID, accept: Bool) {
        guard let handler = cardHandler, let i = messages.firstIndex(where: { $0.id == messageID }) else { return }
        Task {
            let (status, note) = await handler(card, accept)
            guard let j = messages.firstIndex(where: { $0.id == messageID }), var ctx = messages[j].context else { return }
            ctx.card?.status = status
            ctx.card?.note = note
            messages[j].context = ctx
            do { try db?.updateContext(messageID, ctx) } catch { problem = error.localizedDescription }
        }
        _ = i
    }

    /// Replaces a pending card (e.g. after the user edits a proposal).
    func updateCard(_ card: ActionCard, in messageID: UUID) {
        guard let i = messages.firstIndex(where: { $0.id == messageID }) else { return }
        var ctx = messages[i].context ?? MessageContext()
        ctx.card = card
        messages[i].context = ctx
        try? db?.updateContext(messageID, ctx)
    }

    // MARK: Stopping

    /// Stops the reply at whatever point it has reached.
    func stop() {
        guard phase != .idle else { return }   // after completion: nothing to do
        generation?.cancel()
        Task { await provider.cancel() }
    }

    /// Waits for the in-flight turn to finish saving. For tests and orderly shutdown.
    func waitUntilIdle() async { await generation?.value }

    /// Used when switching conversations: finalises synchronously so nothing streams into the wrong chat.
    private func stopImmediately() {
        guard let g = generation, phase != .idle else { return }
        g.cancel()
        Task { await provider.cancel() }
        if let last = messages.last, last.state == .streaming {
            finish(last.id, state: .stopped)
        } else if let turn = activeReply {
            endTurn(turn)
        }
    }

    // MARK: Saving

    private func appendLocally(_ token: String, to id: UUID) {
        guard let i = messages.lastIndex(where: { $0.id == id }) else { return }
        messages[i].text += token
    }

    private func saveProgress(_ id: UUID) {
        guard Date.now.timeIntervalSince(lastSave) >= Self.saveInterval,
              let m = messages.last(where: { $0.id == id }) else { return }
        lastSave = .now
        try? db?.updateMessage(id, text: m.text, state: .streaming)
    }

    /// The only place a reply leaves the streaming state. Safe to call twice.
    private func finish(_ id: UUID, state: ChatMessage.State, errorText: String? = nil) {
        defer { if activeReply == id { phase = .idle; generation = nil; activeReply = nil } }
        guard let i = messages.lastIndex(where: { $0.id == id }), messages[i].state == .streaming else { return }
        let text = Self.tidied(messages[i].text)
        messages[i].text = text
        do {
            if text.isEmpty && state == .stopped {
                try db?.deleteMessage(id)          // stopped before the first word: nothing worth keeping
                messages.remove(at: i)
            } else {
                try db?.updateMessage(id, text: text, state: state, errorText: errorText)
                messages[i].state = state
                messages[i].errorText = errorText
            }
        } catch { problem = error.localizedDescription }
    }

    /// How many recent messages the model is shown. A small model does better with a short, clean history.
    static let historyLimit = 12

    /// The recent conversation as the model sees it. Sentences Milo has said in more than one reply are
    /// left out: a small model copies its own habits, so a line repeated twice soon ends every reply.
    static func promptHistory(_ messages: [ChatMessage]) -> [PromptMessage] {
        let recent = messages.filter { $0.state == .complete || $0.state == .stopped }.suffix(historyLimit)
        func key(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        func sentences(_ t: String) -> [String] { SpokenText.sentences(in: t, from: 0, final: true).0 }
        var seen: [String: Int] = [:]
        for m in recent where m.role == .assistant {
            for k in Set(sentences(m.text).map(key)) where k.count >= 3 { seen[k, default: 0] += 1 }
        }
        var out: [PromptMessage] = []
        for m in recent {
            guard m.role == .assistant else { out.append(PromptMessage(role: .user, text: m.text)); continue }
            // Repeated sentences are cut out of the reply as written, so line breaks (a list, a table, a matrix) survive.
            var copy = m
            for s in sentences(m.text) where seen[key(s), default: 0] >= 2 {
                copy.text = copy.text.replacingOccurrences(of: s, with: "")
            }
            copy.text = copy.text.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            let text = historyText(copy).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty || MemoryPrompts.isDontKnow(text) {
                if out.last?.role == .user { out.removeLast() }   // drop the whole exchange, keeping user/assistant turns alternating
            } else if out.last?.role == .assistant {
                out[out.count - 1].text += "\n" + text   // two in a row (a reply, then a note): one turn for the model
            } else {
                out.append(PromptMessage(role: .assistant, text: text))
            }
        }
        return out
    }

    /// Removes a card note the model wrote itself by copying the ones it sees in its history.
    static func tidied(_ reply: String) -> String {
        reply.replacingOccurrences(of: #"\s*\[(Reminder|Calendar event|Message draft|Memory) \x{201C}[^\]]*\]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the model sees for a past message. Action cards are spelled out with their outcome, so the model
    /// knows what actually happened instead of inventing it ("I made sure lunch is added").
    static func historyText(_ m: ChatMessage) -> String {
        guard let card = m.context?.card else { return m.text }
        let what: String = switch card.kind {
        case .reminder: "Reminder"
        case .calendarEvent: "Calendar event"
        case .messageDraft: "Message draft"
        case .memory: "Memory"
        }
        let outcome: String = switch card.status {
        case .pending: "proposed; the user hasn't confirmed it yet"
        case .done: card.kind == .messageDraft ? "opened in Messages" : "confirmed by the user and saved"
        case .dismissed: "declined by the user; nothing was saved"
        case .failed: "failed" + (card.note.map { ": \($0)" } ?? "")
        }
        return m.text + "\n[\(what) \u{201C}\(card.title)\u{201D}, \(card.detail): \(outcome).]"
    }

    static func title(from text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count > 40 ? String(line.prefix(40)).trimmingCharacters(in: .whitespaces) + "…" : line
    }

    // MARK: Debug

    func seedTestMessages(_ count: Int) {
        guard let db else { return }
        do {
            let convo = try conversation ?? db.createConversation()
            try db.seedTestMessages(count, into: convo.id)
            if convo.title == Conversation.untitled { try db.renameConversation(convo.id, to: "Scroll test") }
            try open(convo.id)
        } catch { problem = error.localizedDescription }
    }
}
