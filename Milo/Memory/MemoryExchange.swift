import Foundation

/// Milo's memories as a plain JSON file, to edit on a computer (Tools/memory-editor.html) and import back.
///
/// The file holds every memory with where it came from, and the documents those can come from. Importing
/// it makes Milo's memories match the file: what was edited is changed, what was deleted is removed. Memories
/// Milo learned after the file was exported are kept, so nothing new is lost by importing an older file.
/// Documents themselves aren't in the file (only their title and whether they are about you), so an import
/// can rename a document or change that flag, never add or delete one.
struct MemoryExchange: Codable, Equatable, Sendable {
    static let format = "milo-memories"
    static let version = 1
    /// The same limit the app uses when you type a memory.
    static let longest = 300

    var format = Self.format
    var version = Self.version
    var exportedAt: Date
    var memories: [Item]
    var documents: [Document]

    struct Item: Codable, Equatable, Sendable {
        var id: String
        var text: String
        var category: String
        var source: Source
        var createdAt: Date?
        var updatedAt: Date?
    }

    struct Source: Codable, Equatable, Sendable {
        /// "chat" (learned from something you said), "document" (read from one of your documents) or "you" (added or checked by you).
        var kind: String
        var document: String?
        var message: String?

        static let chat = "chat", document = "document", you = "you"
    }

    struct Document: Codable, Equatable, Sendable {
        var id: String
        var title: String
        var kind: String
        var pages: Int
        /// true: about you (a CV); false: not (a novel); nil: not checked yet.
        var aboutYou: Bool?
        var addedAt: Date?
    }

    enum Problem: LocalizedError, Equatable {
        case notMilo, tooNew(Int), unreadable(String)
        var errorDescription: String? {
            switch self {
            case .notMilo: "That isn't a Milo memories file. Export one from Settings \u{2192} Memories first."
            case .tooNew(let v): "That file was made by a newer Milo (format \(v)). Update Milo, then import it again."
            case .unreadable(let why): "That file couldn't be read: \(why)"
            }
        }
    }

    // MARK: Writing

    static func make(memories: [Memory], documents: [LibraryDocument], now: Date = .now) -> MemoryExchange {
        let known = Set(documents.map(\.id))
        let items = memories.filter { $0.status == .active }.sorted { $0.createdAt < $1.createdAt }.map { m in
            Item(id: m.id.uuidString, text: m.text, category: m.category.rawValue, source: source(of: m, known: known),
                 createdAt: m.createdAt, updatedAt: m.updatedAt)
        }
        let docs = documents.sorted { $0.addedAt < $1.addedAt }.map {
            Document(id: $0.id.uuidString, title: $0.title, kind: $0.kind.rawValue, pages: $0.pageCount, aboutYou: $0.aboutUser, addedAt: $0.addedAt)
        }
        return MemoryExchange(exportedAt: now, memories: items, documents: docs)
    }

    static func source(of m: Memory, known: Set<UUID>) -> Source {
        if let d = m.sourceDocumentID, known.contains(d) { return Source(kind: Source.document, document: d.uuidString) }
        if m.sourceDocumentID != nil || (m.sourceMessageID == nil && m.confidence == MemoryStore.documentConfidence) {
            return Source(kind: Source.document)   // read from a document Milo can no longer name
        }
        if let msg = m.sourceMessageID { return Source(kind: Source.chat, message: msg.uuidString) }
        return Source(kind: Source.you)
    }

    func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // With milliseconds: two facts saved in the same second must stay in order against `exportedAt`.
        e.dateEncodingStrategy = .custom { date, encoder in
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var c = encoder.singleValueContainer()
            try c.encode(f.string(from: date))
        }
        return try e.encode(self)
    }

    // MARK: Reading

    static func decode(_ data: Data) throws -> MemoryExchange {
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any], (top["format"] as? String) == format else {
            throw Problem.notMilo
        }
        if let v = top["version"] as? Int, v > version { throw Problem.tooNew(v) }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let s = try decoder.singleValueContainer().decode(String.self)
            let plain = ISO8601DateFormatter()
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = plain.date(from: s) ?? fractional.date(from: s) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "\u{201C}\(s)\u{201D} isn't a date"))
        }
        do { return try d.decode(MemoryExchange.self, from: data) } catch let e as DecodingError {
            throw Problem.unreadable(Self.describe(e))
        }
    }

    private static func describe(_ e: DecodingError) -> String {
        func path(_ c: [CodingKey]) -> String { c.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined() }
        switch e {
        case .keyNotFound(let k, let c): return "\(path(c.codingPath + [k])) is missing."
        case .typeMismatch(_, let c), .valueNotFound(_, let c): return "\(path(c.codingPath)) has the wrong kind of value."
        case .dataCorrupted(let c): return c.debugDescription
        @unknown default: return e.localizedDescription
        }
    }
}

/// What importing a file would do, worked out before anything changes so it can be shown first.
struct MemoryImportPlan: Equatable, Sendable {
    var added: [Memory] = []
    var changed: [Change] = []
    var removed: [Memory] = []
    var unchanged = 0
    /// Learned after the file was exported, so not in it: kept.
    var keptNewer = 0
    var documents: [DocumentChange] = []
    var notes: [String] = []

    struct Change: Equatable, Sendable { var old: Memory; var new: Memory }
    struct DocumentChange: Equatable, Sendable {
        var id: UUID
        var title: String
        var newTitle: String?
        var aboutUser: Bool??
    }

    var isEmpty: Bool { added.isEmpty && changed.isEmpty && removed.isEmpty && documents.isEmpty }

    /// "3 added, 2 changed, 10 removed, 1 document updated."
    var summary: String {
        var parts: [String] = []
        if !added.isEmpty { parts.append("\(added.count) added") }
        if !changed.isEmpty { parts.append("\(changed.count) changed") }
        if !removed.isEmpty { parts.append("\(removed.count) removed") }
        if !documents.isEmpty { parts.append("\(documents.count) document\(documents.count == 1 ? "" : "s") updated") }
        return parts.isEmpty ? "Nothing to change: the file matches Milo's memories." : parts.joined(separator: ", ") + "."
    }

    /// Compares the file with what Milo has now.
    static func make(_ file: MemoryExchange, current: [Memory], documents: [LibraryDocument], now: Date = .now) -> MemoryImportPlan {
        var plan = MemoryImportPlan()
        let active = current.filter { $0.status == .active }
        let byID = Dictionary(active.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let docs = Dictionary(documents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<UUID>()
        var skipped = 0, unknownDocs = 0, cut = 0

        for item in file.memories {
            var text = item.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { skipped += 1; continue }
            if text.count > MemoryExchange.longest { text = String(text.prefix(MemoryExchange.longest)); cut += 1 }
            let category = Memory.Category(rawValue: item.category.lowercased()) ?? .other

            var sourceDoc: UUID?, sourceMsg: UUID?
            switch item.source.kind {
            case MemoryExchange.Source.document:
                if let id = item.source.document.flatMap(UUID.init(uuidString:)) {
                    if docs[id] != nil { sourceDoc = id } else { unknownDocs += 1 }
                }
            case MemoryExchange.Source.chat:
                sourceMsg = item.source.message.flatMap(UUID.init(uuidString:))
            default: break
            }

            // An id Milo knows (and hasn't seen already in this file) is an existing memory; anything else is new.
            if let id = UUID(uuidString: item.id), let old = byID[id], seen.insert(id).inserted {
                var new = old
                new.text = text
                new.category = category
                new.sourceDocumentID = sourceDoc
                new.sourceMessageID = sourceMsg
                if new.text == old.text && new.category == old.category && new.sourceDocumentID == old.sourceDocumentID
                    && new.sourceMessageID == old.sourceMessageID {
                    plan.unchanged += 1
                    continue
                }
                // You've checked it: Milo's launch clean-up leaves facts you edited alone.
                new.confidence = 1
                new.updatedAt = now
                plan.changed.append(Change(old: old, new: new))
            } else if !plan.added.contains(where: { $0.text == text }) {
                plan.added.append(Memory(text: text, category: category, sourceMessageID: sourceMsg, sourceDocumentID: sourceDoc,
                                         confidence: 1, createdAt: now, updatedAt: now))
            }
        }

        for m in active where !seen.contains(m.id) {
            if m.createdAt.timeIntervalSince(file.exportedAt) > 0.001 { plan.keptNewer += 1 } else { plan.removed.append(m) }
        }

        for d in file.documents {
            guard let id = UUID(uuidString: d.id), let doc = docs[id] else { continue }
            let title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let rename = !title.isEmpty && title != doc.title ? String(title.prefix(200)) : nil
            let about: Bool?? = d.aboutYou != doc.aboutUser ? .some(d.aboutYou) : .none
            if rename != nil || about != nil { plan.documents.append(DocumentChange(id: id, title: doc.title, newTitle: rename, aboutUser: about)) }
        }

        if skipped > 0 { plan.notes.append("\(skipped) empty memor\(skipped == 1 ? "y was" : "ies were") skipped.") }
        if cut > 0 { plan.notes.append("\(cut) memor\(cut == 1 ? "y was" : "ies were") longer than \(MemoryExchange.longest) characters and \(cut == 1 ? "was" : "were") shortened.") }
        if unknownDocs > 0 { plan.notes.append("\(unknownDocs) memor\(unknownDocs == 1 ? "y names a document" : "ies name documents") no longer in your library; kept without it.") }
        if plan.keptNewer > 0 { plan.notes.append("\(plan.keptNewer) memor\(plan.keptNewer == 1 ? "y" : "ies") learned after the export \(plan.keptNewer == 1 ? "is" : "are") kept.") }
        return plan
    }
}
