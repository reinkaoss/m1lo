import Foundation
import GRDB

struct Memory: Identifiable, Hashable, Sendable {
    enum Category: String, CaseIterable, Codable, Sendable {
        case fact, preference, person, goal, other
        var label: String {
            switch self {
            case .fact: "About you"
            case .preference: "Likes and dislikes"
            case .person: "People"
            case .goal: "Goals"
            case .other: "Other"
            }
        }
    }
    enum Status: String, Sendable { case active, suggested }

    let id: UUID
    var text: String
    var category: Category
    var status: Status
    var sourceMessageID: UUID?
    /// The document the fact was read from (a CV), if it came from one.
    var sourceDocumentID: UUID?
    var confidence: Double
    var pinned: Bool
    let createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), text: String, category: Category, status: Status = .active, sourceMessageID: UUID? = nil,
         sourceDocumentID: UUID? = nil, confidence: Double = 1, pinned: Bool = false, createdAt: Date = .now, updatedAt: Date = .now) {
        self.id = id; self.text = text; self.category = category; self.status = status
        self.sourceMessageID = sourceMessageID; self.sourceDocumentID = sourceDocumentID; self.confidence = confidence; self.pinned = pinned
        self.createdAt = createdAt; self.updatedAt = updatedAt
    }
}

extension AppDatabase {
    func memories(status: Memory.Status? = nil) throws -> [Memory] {
        try writer.read { db in
            let rows = if let status {
                try Row.fetchAll(db, sql: "SELECT * FROM memory WHERE status = ? ORDER BY pinned DESC, updatedAt DESC", arguments: [status.rawValue])
            } else {
                try Row.fetchAll(db, sql: "SELECT * FROM memory ORDER BY pinned DESC, updatedAt DESC")
            }
            return rows.map(Self.memory)
        }
    }

    func memories(ids: [UUID]) throws -> [Memory] {
        guard !ids.isEmpty else { return [] }
        return try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM memory WHERE id IN (\(ids.map { _ in "?" }.joined(separator: ",")))",
                             arguments: StatementArguments(ids.map(\.uuidString))).map(Self.memory)
        }
    }

    func saveMemory(_ m: Memory) throws {
        try writer.write { db in
            try db.execute(sql: """
                INSERT INTO memory (id, text, category, status, sourceMessageId, sourceDocumentId, confidence, pinned, createdAt, updatedAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET text = excluded.text, category = excluded.category, status = excluded.status,
                    sourceMessageId = excluded.sourceMessageId, sourceDocumentId = excluded.sourceDocumentId,
                    confidence = excluded.confidence, pinned = excluded.pinned, updatedAt = excluded.updatedAt
                """, arguments: [m.id.uuidString, m.text, m.category.rawValue, m.status.rawValue, m.sourceMessageID?.uuidString,
                                 m.sourceDocumentID?.uuidString, m.confidence, m.pinned, m.createdAt.timeIntervalSinceReferenceDate, m.updatedAt.timeIntervalSinceReferenceDate])
        }
    }

    /// Saves and deletes in one go, so an import is applied whole or not at all.
    func applyMemoryChanges(save: [Memory], delete: [UUID]) throws {
        try writer.write { db in
            for id in delete { try db.execute(sql: "DELETE FROM memory WHERE id = ?", arguments: [id.uuidString]) }
            for m in save {
                try db.execute(sql: """
                    INSERT INTO memory (id, text, category, status, sourceMessageId, sourceDocumentId, confidence, pinned, createdAt, updatedAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET text = excluded.text, category = excluded.category, status = excluded.status,
                        sourceMessageId = excluded.sourceMessageId, sourceDocumentId = excluded.sourceDocumentId,
                        confidence = excluded.confidence, pinned = excluded.pinned, updatedAt = excluded.updatedAt
                    """, arguments: [m.id.uuidString, m.text, m.category.rawValue, m.status.rawValue, m.sourceMessageID?.uuidString,
                                     m.sourceDocumentID?.uuidString, m.confidence, m.pinned, m.createdAt.timeIntervalSinceReferenceDate,
                                     m.updatedAt.timeIntervalSinceReferenceDate])
            }
        }
    }

    func deleteMemory(_ id: UUID) throws {
        try writer.write { db in try db.execute(sql: "DELETE FROM memory WHERE id = ?", arguments: [id.uuidString]) }
    }

    func deleteAllMemories() throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM memory")
            try db.execute(sql: "INSERT INTO memory_fts(memory_fts) VALUES ('rebuild')")
        }
    }

    /// Keyword search, best match first. `query` is free text; it's turned into a safe FTS query.
    func searchMemories(_ query: String, status: Memory.Status? = .active, limit: Int = 50) throws -> [Memory] {
        guard let match = Self.ftsQuery(query) else { return [] }
        return try writer.read { db in
            var sql = """
                SELECT memory.* FROM memory_fts JOIN memory ON memory.rowid = memory_fts.rowid
                WHERE memory_fts MATCH ?
                """
            var args: [any DatabaseValueConvertible] = [match]
            if let status { sql += " AND memory.status = ?"; args.append(status.rawValue) }
            sql += " ORDER BY bm25(memory_fts) LIMIT ?"
            args.append(limit)
            return try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args)).map(Self.memory)
        }
    }

    static let stopwords: Set<String> = [
        "the", "and", "for", "are", "but", "not", "you", "your", "with", "this", "that", "have", "has", "was", "were",
        "what", "when", "where", "who", "why", "how", "can", "could", "would", "should", "will", "just", "about", "from",
        "into", "out", "our", "they", "them", "their", "there", "then", "than", "its", "it's", "i'm", "i've", "did",
        "does", "doing", "any", "all", "some", "very", "really", "milo", "please", "tell", "know", "think", "like",
        "want", "get", "got", "much", "many", "more", "most", "also", "too", "here", "been", "being", "had", "him",
        "her", "his", "she", "he", "me", "my", "mine", "we", "us", "do", "is", "am", "be", "to", "of", "in", "on", "at",
        "a", "an", "or", "if", "so", "as", "by", "up", "no", "yes", "ok", "okay", "hi", "hey", "hello", "remember",
        // Words that are about asking, not about the content ("use my documents, what's this doc?").
        "use", "using", "used", "user", "users", "document", "documents", "doc", "docs", "file", "files", "pdf", "pdfs",
        "this", "it", "what's", "whats", "that's", "there's", "here's", "let's", "say", "says", "said", "find", "look",
        "show", "give", "need", "which", "read", "check", "summarise", "summarize", "summary",
    ]

    /// Words of three or more letters, minus stopwords, quoted and OR-ed with prefix matching. nil if nothing useful.
    /// What the user said just before a reply: the message a learned fact came from.
    func userMessage(before replyID: UUID) throws -> String? {
        try writer.read { db in
            try String.fetchOne(db, sql: """
                SELECT u.text FROM message r JOIN message u ON u.conversationId = r.conversationId
                WHERE r.id = ? AND u.role = 'user' AND u.seq < r.seq ORDER BY u.seq DESC LIMIT 1
                """, arguments: [replyID.uuidString])
        }
    }

    static func ftsQuery(_ text: String) -> String? {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { $0.count >= 3 && !stopwords.contains($0) }
        let unique = Array(NSOrderedSet(array: words)) as? [String] ?? words
        guard !unique.isEmpty else { return nil }
        // Prefix-match only longer words: "use"* would match "user", "useful", … everywhere.
        return unique.prefix(12).map { $0.count >= 5 ? "\"\($0)\"*" : "\"\($0)\"" }.joined(separator: " OR ")
    }

    private static func memory(_ row: Row) -> Memory {
        Memory(id: UUID(uuidString: row["id"]) ?? UUID(), text: row["text"],
               category: Memory.Category(rawValue: row["category"]) ?? .other,
               status: Memory.Status(rawValue: row["status"]) ?? .suggested,
               sourceMessageID: (row["sourceMessageId"] as String?).flatMap(UUID.init(uuidString:)),
               sourceDocumentID: (row["sourceDocumentId"] as String?).flatMap(UUID.init(uuidString:)),
               confidence: row["confidence"], pinned: row["pinned"],
               createdAt: Date(timeIntervalSinceReferenceDate: row["createdAt"]),
               updatedAt: Date(timeIntervalSinceReferenceDate: row["updatedAt"]))
    }
}
