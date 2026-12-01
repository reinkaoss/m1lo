import AIEngine
import Foundation
import Observation

/// Milo's memories: storage, review, recall into prompts, and suggestions from conversations.
@MainActor @Observable
final class MemoryStore {
    private(set) var all: [Memory] = []
    var problem: String?

    /// Suggest memories from conversations automatically (they still need approving).
    var autoSuggest: Bool {
        didSet { defaults.set(autoSuggest, forKey: Self.autoSuggestKey) }
    }

    var active: [Memory] { all.filter { $0.status == .active } }
    var suggestions: [Memory] { all.filter { $0.status == .suggested } }

    /// Recall limits: what goes into a prompt.
    static let maxPinned = 3
    static let maxRecalled = 5
    static let maxRecallCharacters = 900
    static let includeAllUpTo = 12

    private let db: AppDatabase?
    private let provider: any LocalModelProvider
    private let defaults: UserDefaults
    private var extraction: Task<Void, Never>?
    private static let autoSuggestKey = "memoryAutoSuggest"

    init(db: AppDatabase?, provider: any LocalModelProvider, defaults: UserDefaults = .standard) {
        self.db = db
        self.provider = provider
        self.defaults = defaults
        autoSuggest = defaults.object(forKey: Self.autoSuggestKey) as? Bool ?? true
        reload()
    }

    func reload() {
        do { all = try db?.memories() ?? [] } catch { problem = error.localizedDescription }
    }

    // MARK: Editing

    @discardableResult
    func add(_ text: String, category: Memory.Category = .fact, status: Memory.Status = .active,
             source: UUID? = nil, confidence: Double = 1) -> Memory? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let db else { return nil }
        let m = Memory(text: String(clean.prefix(300)), category: category, status: status, sourceMessageID: source, confidence: confidence)
        do { try db.saveMemory(m); reload(); return m } catch { problem = error.localizedDescription; return nil }
    }

    func update(_ m: Memory) {
        var m = m
        m.text = String(m.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        guard !m.text.isEmpty else { return delete(m) }
        m.updatedAt = .now
        save(m)
    }

    func togglePin(_ m: Memory) { var m = m; m.pinned.toggle(); m.updatedAt = .now; save(m) }
    func approve(_ m: Memory) { var m = m; m.status = .active; m.updatedAt = .now; save(m) }
    func dismiss(_ m: Memory) { delete(m) }

    func delete(_ m: Memory) {
        do { try db?.deleteMemory(m.id); reload() } catch { problem = error.localizedDescription }
    }

    func deleteAll() {
        cancelExtraction()
        do { try db?.deleteAllMemories(); reload() } catch { problem = error.localizedDescription }
    }

    private func save(_ m: Memory) {
        do { try db?.saveMemory(m); reload() } catch { problem = error.localizedDescription }
    }

    func search(_ query: String) -> [Memory] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        let hits = (try? db?.searchMemories(q, status: nil)) ?? []
        // Also match short or partial words the keyword index skips.
        let plain = all.filter { $0.text.localizedCaseInsensitiveContains(q) && !hits.contains($0) }
        return hits + plain
    }

    func memories(ids: [UUID]) -> [Memory] { (try? db?.memories(ids: ids)) ?? [] }

    // MARK: Chat: explicit "remember…"

    func intercept(_ text: String) -> Interception? {
        guard let fact = MemoryExtractor.explicitRequest(text) else { return nil }
        if let existing = active.first(where: { MemoryExtractor.isDuplicate(fact, of: [$0.text]) }) {
            return Interception(reply: "I already have that one: \u{201C}\(existing.text)\u{201D}.",
                                context: MessageContext(memoryIDs: [existing.id]))
        }
        guard let m = add(fact, category: Self.guessCategory(fact)) else { return nil }
        return Interception(reply: "Got it. I'll remember: \u{201C}\(m.text)\u{201D}. You can see or change it in Settings \u{2192} Memories.",
                            context: MessageContext(memoryIDs: [m.id]))
    }

    static func guessCategory(_ text: String) -> Memory.Category {
        let t = text.lowercased()
        if ["like", "love", "hate", "prefer", "favourite", "favorite", "enjoy", "can't stand"].contains(where: t.contains) { return .preference }
        if ["mum", "mom", "dad", "sister", "brother", "friend", "partner", "wife", "husband", "boyfriend", "girlfriend",
            "son", "daughter", "colleague", "boss", "called", "named"].contains(where: t.contains) { return .person }
        if ["want to", "goal", "plan", "trying to", "hope to", "going to", "learning"].contains(where: t.contains) { return .goal }
        return .fact
    }

    // MARK: Chat: recall

    /// Pinned memories plus the most relevant ones for this message, within a size budget.
    func recall(for text: String) -> [Memory] {
        // With only a few memories, include them all: a 2B model answers "what's my name?" far more reliably
        // from the facts in front of it than from whatever a keyword search happened to pick.
        let everything = active.sorted { ($0.pinned ? 0 : 1, $0.createdAt) < ($1.pinned ? 0 : 1, $1.createdAt) }
        if everything.count <= Self.includeAllUpTo, everything.map({ $0.text.count + 3 }).reduce(0, +) <= Self.maxRecallCharacters {
            return everything
        }
        var chosen = Array(active.filter(\.pinned).prefix(Self.maxPinned))
        let hits = (try? db?.searchMemories(text, status: .active, limit: Self.maxRecalled * 2)) ?? []
        let relevant = hits.filter { m in !chosen.contains { $0.id == m.id } }.prefix(Self.maxRecalled)
        chosen += relevant
        var used = 0
        return chosen.filter { m in
            used += m.text.count + 3
            return used <= Self.maxRecallCharacters
        }
    }

    func promptAddition(for text: String) -> PromptAddition {
        let memories = recall(for: text)
        guard !memories.isEmpty else { return PromptAddition() }
        let list = memories.map { "- \($0.text)" }.joined(separator: "\n")
        return PromptAddition(
            system: "Facts about the user (the person you're talking with). Use them whenever they help, for example if the user asks their own name:\n\(list)",
            context: MessageContext(memoryIDs: memories.map(\.id)))
    }

    // MARK: Suggestions from conversation

    func cancelExtraction() {
        extraction?.cancel()
        extraction = nil
    }

    /// Asks the model for memories in the user's message, after Milo has replied. Runs quietly; any
    /// failure is ignored. New memories wait in Suggestions until approved.
    func suggest(from userText: String, messageID: UUID?) {
        guard autoSuggest, MemoryExtractor.worthExtracting(userText) else { return }
        cancelExtraction()
        let provider = provider
        extraction = Task {
            var output = ""
            do {
                for try await event in provider.generate(prompt: MemoryExtractor.prompt(for: userText), options: MemoryExtractor.options) {
                    if case .token(let t) = event { output += t }
                    if Task.isCancelled { return }
                }
            } catch { return }
            guard !Task.isCancelled else { return }
            let known = all.map(\.text)
            for c in MemoryExtractor.parse(output) where !MemoryExtractor.isDuplicate(c.text, of: known) {
                add(c.text, category: c.category, status: .suggested, source: messageID, confidence: 0.6)
            }
        }
    }

    /// For tests.
    func waitForSuggestions() async { await extraction?.value }
}
