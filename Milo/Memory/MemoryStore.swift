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
    /// Every memory is always in mind. Only past this size are the least recently changed ones left out.
    static let maxRecallCharacters = 2400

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
        dropMeaninglessLearnedMemories()
    }

    /// Earlier builds saved a few facts that mean nothing on their own ("The user supports the team.").
    /// Only memories Milo wrote itself are checked; anything you typed is left alone.
    private func dropMeaninglessLearnedMemories() {
        for m in all where m.sourceMessageID != nil && MemoryPrompts.cleanFact(m.text) == nil { try? db?.deleteMemory(m.id) }
        reload()
        for m in all where MemoryPrompts.isIdentityDenial(m.text) { try? db?.deleteMemory(m.id) }
        // Facts an earlier build picked out of a question, or made up: kept only if what the user said supports them.
        for m in all where m.confidence == Self.chatConfidence {
            guard let id = m.sourceMessageID, let said = try? db?.userMessage(before: id) else { continue }
            if MemoryPrompts.isQuestion(said) || !MemoryPrompts.isGrounded(m.text, in: said) { try? db?.deleteMemory(m.id) }
        }
        reload()
        // An earlier build read a novel as if it were the user's CV ("The user is J.R.R. Tolkien."). Facts read
        // from a document are saved together, so a batch that names someone else goes as a whole.
        guard let known = nameFromChat else { return }
        let fromDocuments = all.filter { $0.sourceMessageID == nil && $0.confidence == Self.documentConfidence }.sorted { $0.createdAt < $1.createdAt }
        var batches: [[Memory]] = []
        for m in fromDocuments {
            if let last = batches.last?.last, m.createdAt.timeIntervalSince(last.createdAt) < 0.5 { batches[batches.count - 1].append(m) } else { batches.append([m]) }
        }
        for batch in batches {
            guard let claimed = MemoryPrompts.name(in: batch.map(\.text)), !MemoryPrompts.sameName(claimed, known) else { continue }
            for m in batch { try? db?.deleteMemory(m.id) }
        }
        reload()
    }

    /// Facts read from a document before p27 don't say which one. With a single document about the user,
    /// it can only have been that one.
    func linkDocumentFacts(to aboutUser: [UUID]) {
        guard aboutUser.count == 1, let doc = aboutUser.first else { return }
        let loose = all.filter { $0.sourceMessageID == nil && $0.sourceDocumentID == nil && $0.confidence == Self.documentConfidence }
        guard !loose.isEmpty else { return }
        for var m in loose { m.sourceDocumentID = doc; try? db?.saveMemory(m) }
        reload()
    }

    /// Applies an import worked out by MemoryImportPlan. Returns false (with `problem` set) if it couldn't be saved.
    @discardableResult
    func apply(_ plan: MemoryImportPlan) -> Bool {
        guard let db else { return false }
        do {
            try db.applyMemoryChanges(save: plan.added + plan.changed.map(\.new), delete: plan.removed.map(\.id))
            reload()
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    /// How sure Milo is of a fact picked out of a chat message.
    nonisolated static let chatConfidence = 0.6

    /// How sure Milo is of a fact read from a document; also how those facts are told apart later.
    nonisolated static let documentConfidence = 0.7

    /// The user's name as they gave it in chat, if they have.
    var nameFromChat: String? {
        MemoryPrompts.name(in: all.filter { $0.status == .active && $0.sourceMessageID != nil }.sorted { $0.createdAt < $1.createdAt }.map(\.text))
    }

    func reload() {
        do { all = try db?.memories() ?? [] } catch { problem = error.localizedDescription }
    }

    // MARK: Editing

    @discardableResult
    func add(_ text: String, category: Memory.Category = .fact, status: Memory.Status = .active,
             source: UUID? = nil, document: UUID? = nil, confidence: Double = 1) -> Memory? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let db else { return nil }
        let m = Memory(text: String(clean.prefix(300)), category: category, status: status, sourceMessageID: source,
                       sourceDocumentID: document, confidence: confidence)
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

    /// Everything Milo knows about the user, oldest first. All of it goes into every prompt.
    func recall(for text: String = "") -> [Memory] {
        var used = 0
        let kept = active.sorted { $0.updatedAt > $1.updatedAt }.filter { m in
            used += m.text.count + 3
            return used <= Self.maxRecallCharacters
        }
        return kept.sorted { $0.createdAt < $1.createdAt }
    }

    func promptAddition(for text: String) -> PromptAddition {
        let memories = recall()
        guard !memories.isEmpty, !MemoryPrompts.isGreeting(text) else { return PromptAddition() }
        let list = memories.map { MemoryPrompts.shown($0.text) }
        return PromptAddition(system: MemoryPrompts.facts(list), context: MessageContext(memoryIDs: memories.map(\.id)), userFacts: list)
    }

    // MARK: Learning

    private static let quiet = GenerationOptions(maxTokens: 220, temperature: 0, presencePenalty: 0)

    private func ask(_ prompt: PromptPackage, maxTokens: Int = 220) async -> String? {
        var output = ""
        var options = Self.quiet
        options.maxTokens = maxTokens
        do {
            for try await event in provider.generate(prompt: prompt, options: options) {
                if case .token(let t) = event { output += t }
                if Task.isCancelled { return nil }
            }
        } catch { return nil }
        return Task.isCancelled ? nil : output
    }

    /// Chat messages that are about memory itself: "remember that…", "add this to your memory…", "update your memory".
    func interceptInChat(_ text: String, recent: [(fromUser: Bool, text: String)]) async -> Interception? {
        if let fact = MemoryExtractor.explicitRequest(text) {
            if let existing = active.first(where: { MemoryExtractor.isDuplicate(fact, of: [$0.text]) }) {
                return Interception(reply: "I already have that one: \u{201C}\(existing.text)\u{201D}.", context: MessageContext(memoryIDs: [existing.id]))
            }
            // Put it in the third person ("The user's sister is called Ana"), which the model reads more reliably
            // than "my…". If that fails, the user's own words are kept.
            var texts: [(String, Memory.Category)] = []
            if let output = await ask(MemoryExtractor.prompt(for: fact)) {
                texts = MemoryExtractor.parse(output).filter { !MemoryExtractor.isDuplicate($0.text, of: active.map(\.text)) }.map { ($0.text, $0.category) }
            }
            if texts.isEmpty { texts = [(fact, Self.guessCategory(fact))] }
            texts = texts.filter { MemoryPrompts.isGrounded($0.0, in: fact) }
            if texts.isEmpty { texts = [(fact, Self.guessCategory(fact))] }
            let saved = texts.compactMap { add($0.0, category: $0.1) }
            guard !saved.isEmpty else { return nil }
            let removed = removeContradicted(by: saved)
            var reply = "Got it. I'll remember: " + saved.map { "\u{201C}\($0.text)\u{201D}" }.joined(separator: " and ") + "."
            if !removed.isEmpty { reply += " That replaces " + removed.map { "\u{201C}\($0.text)\u{201D}" }.joined(separator: " and ") + "." }
            return Interception(reply: reply, context: MessageContext(memoryIDs: saved.map(\.id)))
        }
        guard MemoryExtractor.asksToUpdate(text) else { return nil }
        let change = await revise(recent)
        guard !change.added.isEmpty else {
            return Interception(reply: "Tell me what to remember in one sentence, for example: \u{201C}Remember that I support S\u{00E3}o Paulo FC.\u{201D}")
        }
        return Interception(reply: Self.describe(change), context: MessageContext(memoryIDs: change.added.map(\.id)))
    }

    static func describe(_ change: (added: [Memory], removed: [Memory])) -> String {
        var s = "Saved to my memory: " + change.added.map { "\u{201C}\($0.text)\u{201D}" }.joined(separator: " and ") + "."
        if !change.removed.isEmpty { s += " That replaces " + change.removed.map { "\u{201C}\($0.text)\u{201D}" }.joined(separator: " and ") + "." }
        return s
    }

    /// Works out what the recent conversation changes about the saved facts, then applies it.
    /// A correction about something already saved rewrites that one fact; anything else is added.
    func revise(_ recent: [(fromUser: Bool, text: String)]) async -> (added: [Memory], removed: [Memory]) {
        let current = active.sorted { $0.createdAt < $1.createdAt }
        let userSaid = recent.filter(\.fromUser).suffix(2).map(\.text).joined(separator: " ")
        let assistantSaid = recent.last { !$0.fromUser }?.text ?? ""
        if let i = MemoryPrompts.factCorrected(in: current.map(\.text), assistantSaid: assistantSaid, userSaid: userSaid),
           let output = await ask(MemoryPrompts.rewritePrompt(fact: current[i].text, assistantSaid: assistantSaid, userSaid: userSaid), maxTokens: 80),
           let fixed = MemoryPrompts.cleanFact(output.components(separatedBy: "\n").first ?? output),
           MemoryExtractor.normalised(fixed) != MemoryExtractor.normalised(current[i].text) {
            let old = current[i]
            var m = old
            m.text = MemoryPrompts.corrected(old: old.text, rewrite: fixed, userSaid: userSaid)
            update(m)
            return ([m], [old])
        }
        guard !Task.isCancelled,
              let output = await ask(MemoryPrompts.reviserPrompt(facts: current.map(\.text), conversation: Array(recent.suffix(6)))) else { return ([], []) }
        let revision = MemoryPrompts.parseRevision(output, factCount: current.count)
        let adds = revision.add.filter { !MemoryExtractor.isDuplicate($0, of: current.map(\.text)) }
        guard !adds.isEmpty else { return ([], []) }
        let removed = current.filter { old in adds.contains { MemoryPrompts.subsumes(new: $0, old: old.text) || MemoryPrompts.contradicts(new: $0, old: old.text) } }
        for m in removed { try? db?.deleteMemory(m.id) }
        reload()
        let added = adds.compactMap { add($0, category: Self.guessCategory($0), confidence: 0.8) }
        return (added, removed)
    }

    /// Deletes the saved facts that the new ones overrule (an old address, a denied claim). Returns them.
    @discardableResult
    func removeContradicted(by new: [Memory]) -> [Memory] {
        let ids = Set(new.map(\.id))
        let gone = active.filter { old in !ids.contains(old.id) && new.contains { MemoryPrompts.contradicts(new: $0.text, old: old.text) } }
        for m in gone { try? db?.deleteMemory(m.id) }
        for m in new where MemoryPrompts.isIdentityDenial(m.text) { try? db?.deleteMemory(m.id) }   // it has done its job
        reload()
        return gone
    }

    func cancelExtraction() {
        extraction?.cancel()
        extraction = nil
    }

    /// After Milo has replied: learns from what the user said. A correction ("No, I support them") updates the
    /// saved facts; anything else worth keeping is added. Runs quietly; `done` gets what changed, if anything.
    func learn(from userText: String, recent: [(fromUser: Bool, text: String)], messageID: UUID?,
               done: (@MainActor (_ added: [Memory], _ removed: [Memory]) -> Void)? = nil) {
        guard autoSuggest else { return }
        let correction = MemoryExtractor.isCorrection(userText)
        guard correction || (MemoryExtractor.worthExtracting(userText) && !MemoryPrompts.isQuestion(userText)) else { return }
        cancelExtraction()
        extraction = Task {
            if correction {
                let change = await revise(recent)
                if !change.added.isEmpty, !Task.isCancelled { done?(change.added, change.removed) }
                return
            }
            guard let output = await ask(MemoryExtractor.prompt(for: userText), maxTokens: 160) else { return }
            var added: [Memory] = []
            for c in MemoryExtractor.parse(output) where MemoryPrompts.isGrounded(c.text, in: userText) && !MemoryExtractor.isDuplicate(c.text, of: all.map(\.text)) {
                if let m = add(c.text, category: c.category, source: messageID, confidence: Self.chatConfidence) { added.append(m) }
            }
            let removed = removeContradicted(by: added)
            if !added.isEmpty { done?(added, removed) }
        }
    }

    /// Facts about the user stated in one of their own documents (a CV, a letter). Returns what was newly saved,
    /// or nil when the document isn't about the user (or couldn't be read just now).
    @discardableResult
    func learnFromDocument(title: String, text: String, document: UUID? = nil) async -> [Memory]? {
        guard autoSuggest, !text.isEmpty, let output = await ask(MemoryPrompts.profilePrompt(title: title, text: text), maxTokens: 600) else { return nil }
        let facts = MemoryPrompts.parseProfile(output)
        // A book or an article is someone else's story, whatever the model made of it.
        guard MemoryPrompts.profileIsAboutUser(facts, knownName: nameFromChat ?? MemoryPrompts.name(in: all.map(\.text))) else { return nil }
        var added: [Memory] = []
        for fact in facts where !MemoryExtractor.isDuplicate(fact, of: all.map(\.text)) {
            if let m = add(fact, category: Self.guessCategory(fact), document: document, confidence: Self.documentConfidence) { added.append(m) }
        }
        return added
    }

    /// For tests.
    func waitForSuggestions() async { await extraction?.value }
}
