import Foundation

/// Extra information saved with a message: what Milo drew on, and any action he proposed.
struct MessageContext: Codable, Hashable, Sendable {
    /// Memories that were in the prompt. Only IDs, so deleting a memory removes it everywhere.
    var memoryIDs: [UUID] = []
    /// Document passages that were in the prompt, for citations.
    var sources: [SourceRef] = []
    /// Something Milo proposes doing, which needs the user's tap.
    var card: ActionCard?

    var isEmpty: Bool { memoryIDs.isEmpty && sources.isEmpty && card == nil }

    static func decode(_ json: String?) -> MessageContext? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(MessageContext.self, from: data)
    }
    func encoded() -> String? {
        guard !isEmpty, let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

struct SourceRef: Codable, Hashable, Sendable, Identifiable {
    var number: Int
    var documentID: UUID
    var title: String
    var page: Int?
    var excerpt: String
    /// True when `page` counts chapters (EPUB), not pages.
    var chapters: Bool?
    var id: Int { number }
    var label: String { page.map { "\(title), \(chapters == true ? "chapter" : "page") \($0)" } ?? title }
}

/// A proposed action shown under a reply. Nothing happens until the user taps the primary button.
struct ActionCard: Codable, Hashable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable { case reminder, calendarEvent, messageDraft, memory }
    enum Status: String, Codable, Sendable { case pending, done, dismissed, failed }

    var id = UUID()
    var kind: Kind
    var title: String
    var detail: String
    /// Kind-specific JSON, decoded by the feature that handles the card.
    var payload: String
    var status = Status.pending
    var primaryLabel: String
    var note: String?

    func decodePayload<T: Decodable>(_ type: T.Type) -> T? {
        guard let data = payload.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
    static func payload<T: Encodable>(_ value: T) -> String {
        (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}
