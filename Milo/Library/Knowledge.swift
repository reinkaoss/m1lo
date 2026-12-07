import Accelerate
import Foundation
import GRDB
import MLXEngine

/// Turns text into vectors, for search by meaning ("where did she grow up?" finds "raised in Leeds").
protocol TextEmbedding: Sendable {
    /// One unit-length vector per text. `asQuery` marks a question rather than a passage.
    func embed(_ texts: [String], asQuery: Bool) async throws -> [[Float]]
}

/// Decides whether a passage is worth showing the model for a question. Knowledge is always on, so this
/// is what keeps ordinary chat ordinary: a passage is used only when it clearly relates to the question.
enum Relevance {
    /// Meaning match: cosine similarity at or above this counts as relevant (measured; see MLXTextEmbedder).
    static let meaningThreshold = MLXTextEmbedder.relevanceThreshold

    /// The words that carry the question: lowercased stems, without filler words.
    static func words(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { $0.count >= 3 && !AppDatabase.stopwords.contains($0) }
            .map(stem)
            .filter { seen.insert($0).inserted }
    }

    /// A light stemmer: "jobs" and "job", "raised" and "raise", "cooking" and "cook" meet.
    static func stem(_ word: String) -> String {
        var w = word
        if w.hasSuffix("'s") { w.removeLast(2) }
        for suffix in ["ing", "ed", "es", "s", "e"] where w.count - suffix.count >= 3 && w.hasSuffix(suffix) {
            w.removeLast(suffix.count)
            break
        }
        return w
    }

    /// Keyword match: at least 60% of the question's words are in the passage (so both of two, two of
    /// three), and a one-word question needs a substantial word. `strict` also asks for two matches,
    /// for looser sources.
    static func keywordRelevant(_ question: String, _ passage: String, strict: Bool = false) -> Bool {
        keywordRelevant(words: words(question), passage, strict: strict)
    }

    /// The same, for question words already chosen (for example with the library's everyday words removed).
    static func keywordRelevant(words q: [String], _ passage: String, strict: Bool = false) -> Bool {
        guard !q.isEmpty else { return false }
        let p = Set(words(passage))
        let m = q.filter(p.contains).count
        guard m > 0 else { return false }
        let share = Double(m) / Double(q.count)
        if strict { return m >= 2 && share >= 0.6 }
        if q.count == 1 { return q[0].count >= 5 }
        return share >= 0.6
    }

    static func dot(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        return vDSP.dot(a, b)
    }
}

/// The bundled search model, bge-small-en-v1.5, running on MLX.
struct SearchModel: TextEmbedding {
    let embedder: MLXTextEmbedder

    /// nil in the simulator (no MLX there) or if the model isn't in the app.
    static func bundled() -> SearchModel? {
        #if targetEnvironment(simulator)
        return nil
        #else
        guard let folder = Bundle.main.url(forResource: "bge-small-en-v1.5", withExtension: nil, subdirectory: "SearchModel"),
              MLXTextEmbedder.isModelFolder(folder) else { return nil }
        return SearchModel(embedder: MLXTextEmbedder(directory: folder))
        #endif
    }

    func embed(_ texts: [String], asQuery: Bool) async throws -> [[Float]] {
        try await embedder.embed(texts, asQuery: asQuery)
    }
}

// MARK: - Storage

extension AppDatabase {
    /// The question words that say something in this library: a word found in more than half of all
    /// passages (like "chapter", or a hero's name in a novel) can't tell one passage from another.
    func informativeWords(_ words: [String]) throws -> [String] {
        try writer.read { db in
            let total = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM chunk") ?? 0
            guard total >= 8 else { return words }
            return try words.filter { w in
                let safe = w.filter { $0.isLetter || $0.isNumber }
                guard !safe.isEmpty else { return false }
                let n = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM chunk_fts WHERE chunk_fts MATCH ?", arguments: ["\"\(safe)\"*"]) ?? 0
                return n * 2 <= total
            }
        }
    }

    /// Passages that have no embedding yet, oldest first.
    func chunksMissingEmbedding(limit: Int) throws -> [(id: Int64, text: String)] {
        try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT c.id, c.text FROM chunk c JOIN document d ON d.id = c.documentId
                WHERE c.embedding IS NULL AND d.status = 'ready' ORDER BY c.id LIMIT ?
                """, arguments: [limit]).map { ($0["id"], $0["text"]) }
        }
    }

    func setEmbeddings(_ items: [(id: Int64, vector: [Float])]) throws {
        try writer.write { db in
            for item in items {
                let data = item.vector.withUnsafeBufferPointer { Data(buffer: $0) }
                try db.execute(sql: "UPDATE chunk SET embedding = ? WHERE id = ?", arguments: [data, item.id])
            }
        }
    }

    func allEmbeddings() throws -> [(id: Int64, vector: [Float])] {
        try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT c.id, c.embedding FROM chunk c JOIN document d ON d.id = c.documentId
                WHERE c.embedding IS NOT NULL AND d.status = 'ready'
                """).compactMap { row in
                guard let data = row["embedding"] as Data?, data.count % MemoryLayout<Float>.size == 0 else { return nil }
                let vector = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                return (row["id"], vector)
            }
        }
    }

    /// Passages by id, in the order given.
    func passages(ids: [Int64]) throws -> [Passage] {
        guard !ids.isEmpty else { return [] }
        return try writer.read { db in
            let marks = ids.map { _ in "?" }.joined(separator: ",")
            let rows = try Row.fetchAll(db, sql: """
                SELECT c.id, c.documentId, c.page, c.text, d.title, d.kind FROM chunk c JOIN document d ON d.id = c.documentId
                WHERE c.id IN (\(marks)) AND d.status = 'ready'
                """, arguments: StatementArguments(ids))
            let byID = Dictionary(rows.map { ($0["id"] as Int64, Self.passage($0)) }, uniquingKeysWith: { a, _ in a })
            return ids.compactMap { byID[$0] }
        }
    }

    static func passage(_ row: Row) -> Passage {
        Passage(documentID: UUID(uuidString: row["documentId"]) ?? UUID(), title: row["title"], page: row["page"], text: row["text"],
                chapters: (row["kind"] as String?) == DocumentText.Kind.epub.rawValue)
    }
}

// MARK: - Past conversations

struct PastMessage: Hashable, Sendable {
    var text: String
    var fromUser: Bool
    var date: Date
}

extension AppDatabase {
    /// What the user said in other conversations that matches the question, best first. Milo's own old
    /// replies are left out: they aren't a reliable source, and showing them invites the model to repeat them.
    func searchMessages(_ query: String, excluding conversation: UUID?, limit: Int) throws -> [PastMessage] {
        guard let match = Self.ftsQuery(query) else { return [] }
        return try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT m.text, m.role, m.createdAt FROM message_fts JOIN message m ON m.rowid = message_fts.rowid
                WHERE message_fts MATCH ? AND m.state IN ('complete', 'stopped') AND m.role = 'user' AND m.conversationId != ?
                ORDER BY bm25(message_fts) LIMIT ?
                """, arguments: [match, conversation?.uuidString ?? "", limit]).map {
                PastMessage(text: $0["text"], fromUser: ($0["role"] as String) == "user", date: Date(timeIntervalSinceReferenceDate: $0["createdAt"]))
            }
        }
    }
}

/// What was said in earlier conversations, offered to the model when it clearly relates to the question.
enum ConversationRecall {
    static let maxSnippets = 2
    static let snippetCharacters = 320

    static func snippets(db: AppDatabase?, question: String, current: UUID?) -> [PastMessage] {
        let hits = (try? db?.searchMessages(question, excluding: current, limit: 12)) ?? []
        var out: [PastMessage] = []
        for m in hits where Relevance.keywordRelevant(question, m.text, strict: true) && !out.contains(where: { $0.text == m.text }) {
            out.append(m)
            if out.count == maxSnippets { break }
        }
        return out
    }

    static func promptText(_ snippets: [PastMessage], calendar: Calendar = .current) -> String {
        guard !snippets.isEmpty else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB"); f.calendar = calendar; f.timeZone = calendar.timeZone; f.dateFormat = "d MMM yyyy"
        let lines = snippets.map { m -> String in
            let text = m.text.count > snippetCharacters ? String(m.text.prefix(snippetCharacters)) + "\u{2026}" : m.text
            return "- \(f.string(from: m.date)), \(m.fromUser ? "the user said" : "you said"): \u{201C}\(text)\u{201D}"
        }
        return "From earlier conversations with the user (use only if it helps answer):\n" + lines.joined(separator: "\n")
    }
}
