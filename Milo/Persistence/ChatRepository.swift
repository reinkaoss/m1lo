import Foundation
import GRDB

struct Conversation: Identifiable, Hashable, Sendable {
    let id: UUID
    var title: String
    let createdAt: Date
    var updatedAt: Date
    var messageCount = 0

    static let untitled = "New conversation"
}

struct ChatMessage: Identifiable, Hashable, Sendable {
    enum Role: String, Sendable { case user, assistant }
    enum State: String, Sendable {
        case complete
        /// Being written right now. Only ever seen mid-generation; repaired on launch if the app was killed.
        case streaming
        /// The user tapped stop; `text` is what arrived before that.
        case stopped
        /// The model threw; `errorText` says why.
        case failed
        /// The app was closed or crashed mid-reply.
        case interrupted

        var canRetry: Bool { self != .streaming }
    }

    let id: UUID
    let conversationID: UUID
    let seq: Int
    let role: Role
    var text: String
    var state: State
    var errorText: String?
    let createdAt: Date
    var context: MessageContext?
}

extension AppDatabase {
    // MARK: Conversations

    func conversations() throws -> [Conversation] {
        try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT c.*, (SELECT COUNT(*) FROM message m WHERE m.conversationId = c.id) AS messageCount
                FROM conversation c ORDER BY c.updatedAt DESC
                """).map(Self.conversation)
        }
    }

    func createConversation(at date: Date = .now) throws -> Conversation {
        let c = Conversation(id: UUID(), title: Conversation.untitled, createdAt: date, updatedAt: date)
        try writer.write { db in
            try db.execute(sql: "INSERT INTO conversation (id, title, createdAt, updatedAt) VALUES (?, ?, ?, ?)",
                           arguments: [c.id.uuidString, c.title, date.timeIntervalSinceReferenceDate, date.timeIntervalSinceReferenceDate])
        }
        return c
    }

    func renameConversation(_ id: UUID, to title: String) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE conversation SET title = ? WHERE id = ?", arguments: [title, id.uuidString])
        }
    }

    func deleteConversation(_ id: UUID) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM conversation WHERE id = ?", arguments: [id.uuidString])
        }
    }

    // MARK: Messages

    func messages(in conversation: UUID) throws -> [ChatMessage] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM message WHERE conversationId = ? ORDER BY seq",
                             arguments: [conversation.uuidString]).map(Self.message)
        }
    }

    /// Appends a message with the next sequence number and touches the conversation.
    @discardableResult
    func appendMessage(to conversation: UUID, role: ChatMessage.Role, text: String, state: ChatMessage.State,
                       context: MessageContext? = nil, at date: Date = .now) throws -> ChatMessage {
        try writer.write { db in
            let seq = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(seq), -1) + 1 FROM message WHERE conversationId = ?",
                                       arguments: [conversation.uuidString]) ?? 0
            let m = ChatMessage(id: UUID(), conversationID: conversation, seq: seq, role: role, text: text,
                                state: state, errorText: nil, createdAt: date, context: context)
            try Self.insert(m, db)
            try db.execute(sql: "UPDATE conversation SET updatedAt = ? WHERE id = ?",
                           arguments: [date.timeIntervalSinceReferenceDate, conversation.uuidString])
            return m
        }
    }

    func updateMessage(_ id: UUID, text: String, state: ChatMessage.State, errorText: String? = nil) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE message SET text = ?, state = ?, errorText = ? WHERE id = ?",
                           arguments: [text, state.rawValue, errorText, id.uuidString])
        }
    }

    func updateContext(_ id: UUID, _ context: MessageContext?) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE message SET context = ? WHERE id = ?", arguments: [context?.encoded(), id.uuidString])
        }
    }

    func message(_ id: UUID) throws -> ChatMessage? {
        try writer.read { db in try Row.fetchOne(db, sql: "SELECT * FROM message WHERE id = ?", arguments: [id.uuidString]).map(Self.message) }
    }

    func deleteMessage(_ id: UUID) throws {
        try writer.write { db in try db.execute(sql: "DELETE FROM message WHERE id = ?", arguments: [id.uuidString]) }
    }

    /// Repairs replies that were mid-stream when the app was killed. Run once at launch, before any generation.
    /// Empty ones are removed; partial ones are kept and marked interrupted.
    @discardableResult
    func recoverInterruptedReplies() throws -> Int {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM message WHERE state = 'streaming' AND text = ''")
            let removed = db.changesCount
            try db.execute(sql: "UPDATE message SET state = 'interrupted' WHERE state = 'streaming'")
            return removed + db.changesCount
        }
    }

    /// For scroll-performance testing: adds `count` alternating messages in one transaction.
    func seedTestMessages(_ count: Int, into conversation: UUID) throws {
        try writer.write { db in
            var seq = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(seq), -1) + 1 FROM message WHERE conversationId = ?",
                                       arguments: [conversation.uuidString]) ?? 0
            let start = Date.now.addingTimeInterval(-Double(count) * 30)
            for i in 0..<count {
                let user = i % 2 == 0
                let text = user ? "Test message \(i + 1)" : "Reply \(i + 1). " + String(repeating: "Some filler text so bubbles vary in height. ", count: i % 5 + 1)
                try Self.insert(ChatMessage(id: UUID(), conversationID: conversation, seq: seq, role: user ? .user : .assistant,
                                            text: text, state: .complete, errorText: nil,
                                            createdAt: start.addingTimeInterval(Double(i) * 30)), db)
                seq += 1
            }
        }
    }

    // MARK: Row mapping

    private static func insert(_ m: ChatMessage, _ db: Database) throws {
        try db.execute(sql: """
            INSERT INTO message (id, conversationId, seq, role, text, state, errorText, createdAt, context)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [m.id.uuidString, m.conversationID.uuidString, m.seq, m.role.rawValue, m.text,
                             m.state.rawValue, m.errorText, m.createdAt.timeIntervalSinceReferenceDate, m.context?.encoded()])
    }

    private static func conversation(_ row: Row) -> Conversation {
        Conversation(id: UUID(uuidString: row["id"]) ?? UUID(), title: row["title"],
                     createdAt: Date(timeIntervalSinceReferenceDate: row["createdAt"]),
                     updatedAt: Date(timeIntervalSinceReferenceDate: row["updatedAt"]),
                     messageCount: row["messageCount"] ?? 0)
    }

    private static func message(_ row: Row) -> ChatMessage {
        ChatMessage(id: UUID(uuidString: row["id"]) ?? UUID(), conversationID: UUID(uuidString: row["conversationId"]) ?? UUID(),
                    seq: row["seq"], role: ChatMessage.Role(rawValue: row["role"]) ?? .assistant, text: row["text"],
                    state: ChatMessage.State(rawValue: row["state"]) ?? .interrupted, errorText: row["errorText"],
                    createdAt: Date(timeIntervalSinceReferenceDate: row["createdAt"]),
                    context: MessageContext.decode(row["context"]))
    }
}
