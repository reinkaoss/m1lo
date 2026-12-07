import AIEngine
import Foundation
import Testing
@testable import Milo

private func defaults() -> UserDefaults { UserDefaults(suiteName: "milo-exchange-\(UUID().uuidString)")! }

@MainActor
struct MemoryExchangeTests {
    let db: AppDatabase
    let cv = LibraryDocument(id: UUID(), title: "Victor-Biscio-2025-CV", fileName: "cv.pdf", kind: .pdf, bytes: 1, pageCount: 2,
                             status: .ready, addedAt: .now.addingTimeInterval(-3600))
    let book = LibraryDocument(id: UUID(), title: "Tolkien", fileName: "lotr.pdf", kind: .pdf, bytes: 1, pageCount: 1200,
                               status: .ready, addedAt: .now.addingTimeInterval(-1800))

    init() throws {
        db = try AppDatabase.inMemory()
        try db.insertDocument(cv)
        try db.insertDocument(book)
        try db.setDocumentAboutUser(cv.id, true)
        try db.setDocumentAboutUser(book.id, false)
    }

    func app() -> AppModel { AppModel(db: db, defaults: defaults(), notifications: FakeNotifications(), safetyDirectory: nil) }

    func seed(_ a: AppModel) throws -> (typed: Memory, chat: Memory, doc: Memory) {
        let convo = try db.createConversation()
        _ = try db.appendMessage(to: convo.id, role: .user, text: "I live in London", state: .complete)
        let reply = try db.appendMessage(to: convo.id, role: .assistant, text: "Noted.", state: .complete)
        let typed = try #require(a.memory.add("The user's sister is called Ana.", category: .person))
        let chat = try #require(a.memory.add("The user lives in London.", source: reply.id, confidence: MemoryStore.chatConfidence))
        let doc = try #require(a.memory.add("The user works as a Digital Operations Manager.", document: cv.id, confidence: MemoryStore.documentConfidence))
        return (typed, chat, doc)
    }

    @Test func exportNamesEverySource() throws {
        let a = app()
        let m = try seed(a)
        let file = try MemoryExchange.decode(try a.exportMemories())
        #expect(file.format == "milo-memories" && file.version == 1)
        let byText = Dictionary(uniqueKeysWithValues: file.memories.map { ($0.text, $0) })
        #expect(byText[m.typed.text]?.source.kind == "you")
        #expect(byText[m.chat.text]?.source == .init(kind: "chat", message: m.chat.sourceMessageID?.uuidString))
        #expect(byText[m.doc.text]?.source == .init(kind: "document", document: cv.id.uuidString))
        #expect(byText[m.typed.text]?.category == "person")
        #expect(file.documents.map(\.title) == ["Victor-Biscio-2025-CV", "Tolkien"])
        #expect(file.documents.map(\.aboutYou) == [true, false])
    }

    @Test func importingTheSameFileChangesNothing() throws {
        let a = app()
        _ = try seed(a)
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        try a.exportMemories().write(to: url)
        let plan = try a.planImport(url)
        #expect(plan.isEmpty && plan.unchanged == 3)
        #expect(plan.summary.hasPrefix("Nothing to change"))
    }

    @Test func editsAreAppliedAndShownFirst() throws {
        let a = app()
        let m = try seed(a)
        var file = try MemoryExchange.decode(try a.exportMemories())
        let later = file.exportedAt
        // Edited text, a fact moved to the CV, a deletion, a new memory, and the book marked as about the user.
        file.memories = file.memories.compactMap { item in
            var i = item
            if i.text == m.typed.text { i.text = "The user's sister is called Ana and lives in Porto." }
            if i.text == m.chat.text { i.source = .init(kind: "document", document: cv.id.uuidString) }
            if i.text == m.doc.text { return nil }
            return i
        }
        file.memories.append(.init(id: "new-1", text: "The user plays five-a-side on Thursdays.", category: "fact", source: .init(kind: "you")))
        file.documents[1].aboutYou = true
        file.documents[0].title = "My CV"
        // Something Milo learned after the export: not in the file, but kept.
        let newer = try #require(a.memory.add("The user is learning Italian."))
        #expect(newer.createdAt > later)

        let plan = MemoryImportPlan.make(file, current: a.memory.all, documents: a.documents.documents)
        #expect(plan.summary == "1 added, 2 changed, 1 removed, 2 documents updated.")
        #expect(plan.keptNewer == 1)
        #expect(plan.changed.allSatisfy { $0.new.confidence == 1 })   // checked by the user: the launch clean-up leaves them alone

        a.applyImport(plan)
        let texts = Set(a.memory.active.map(\.text))
        #expect(texts == ["The user's sister is called Ana and lives in Porto.", "The user lives in London.",
                          "The user plays five-a-side on Thursdays.", "The user is learning Italian."])
        #expect(a.memory.active.first { $0.text == "The user lives in London." }?.sourceDocumentID == cv.id)
        #expect(a.documents.documents.first { $0.id == book.id }?.aboutUser == true)
        #expect(a.documents.documents.first { $0.id == cv.id }?.title == "My CV")

        // And it survives a restart, including Milo's launch clean-up.
        let again = app()
        #expect(Set(again.memory.active.map(\.text)) == texts)
    }

    @Test func badFilesAreRefusedClearly() throws {
        #expect(throws: MemoryExchange.Problem.notMilo) { try MemoryExchange.decode(Data(#"{"memories": []}"#.utf8)) }
        #expect(throws: MemoryExchange.Problem.notMilo) { try MemoryExchange.decode(Data("not json".utf8)) }
        #expect(throws: MemoryExchange.Problem.tooNew(2)) { try MemoryExchange.decode(Data(#"{"format": "milo-memories", "version": 2}"#.utf8)) }
        do {
            _ = try MemoryExchange.decode(Data(#"{"format": "milo-memories", "version": 1, "exportedAt": "2026-12-02T10:00:00Z", "memories": [{"id": "x", "category": "fact", "source": {"kind": "you"}}], "documents": []}"#.utf8))
            Issue.record("should have failed")
        } catch let e as MemoryExchange.Problem {
            #expect(e.errorDescription?.contains("memories[0].text is missing") == true)
        }
        // Dates written by a browser carry milliseconds.
        let fromEditor = #"{"format": "milo-memories", "version": 1, "exportedAt": "2026-12-02T10:00:00.123Z", "memories": [], "documents": []}"#
        #expect(try MemoryExchange.decode(Data(fromEditor.utf8)).memories.isEmpty)
    }

    @Test func messyEditsAreTidiedNotTrusted() throws {
        let a = app()
        let m = try seed(a)
        var file = try MemoryExchange.decode(try a.exportMemories())
        file.memories.append(.init(id: m.typed.id.uuidString, text: "A second copy with the same id", category: "FACT", source: .init(kind: "you")))
        file.memories.append(.init(id: "n", text: "   ", category: "fact", source: .init(kind: "you")))
        file.memories.append(.init(id: "n2", text: String(repeating: "a", count: 400), category: "nonsense", source: .init(kind: "document", document: UUID().uuidString)))
        let plan = MemoryImportPlan.make(file, current: a.memory.all, documents: a.documents.documents)
        #expect(plan.added.count == 2)   // the duplicate id becomes a new memory; the empty one is skipped
        #expect(plan.added.last?.text.count == 300 && plan.added.last?.category == .other && plan.added.last?.sourceDocumentID == nil)
        #expect(plan.notes.count == 3)
    }

    @Test func oldDocumentFactsAreLinkedToTheCV() throws {
        let s = MemoryStore(db: db, provider: MockModelProvider(timing: .instant), defaults: defaults())
        s.add("The user lives in London, United Kingdom.", confidence: MemoryStore.documentConfidence)
        s.linkDocumentFacts(to: [cv.id])
        #expect(s.active.first?.sourceDocumentID == cv.id)
    }

    @Test func documentFlagsMoveOutOfSettings() throws {
        let d = defaults()
        try db.setDocumentAboutUser(cv.id, nil)
        try db.setDocumentAboutUser(book.id, nil)
        d.set([cv.id.uuidString, book.id.uuidString], forKey: "documentsReadForFacts2")
        d.set([cv.id.uuidString], forKey: "documentsAboutUser")
        let a = AppModel(db: db, defaults: d, notifications: FakeNotifications(), safetyDirectory: nil)
        a.learnFromNextDocument()
        #expect(a.documents.documents.first { $0.id == cv.id }?.aboutUser == true)
        #expect(a.documents.documents.first { $0.id == book.id }?.aboutUser == false)
        #expect(d.stringArray(forKey: "documentsReadForFacts2") == nil)
    }

    /// The exact file Tools/memory-editor.html saved after merging, deleting, moving, adding and marking a document.
    @Test func whatTheEditorSavesImportsCleanly() throws {
        let db = try AppDatabase.inMemory()
        let cv = LibraryDocument(id: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!, title: "Sam-Carter-CV", fileName: "a.pdf", kind: .pdf,
                                 bytes: 1, pageCount: 2, status: .ready, addedAt: .now)
        let book = LibraryDocument(id: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!, title: "Treasure Island", fileName: "b.pdf", kind: .pdf,
                                   bytes: 1, pageCount: 300, status: .ready, addedAt: .now)
        try db.insertDocument(cv); try db.insertDocument(book)
        try db.setDocumentAboutUser(cv.id, true)
        let made = ISO8601DateFormatter().date(from: "2026-12-02T10:00:00Z")!
        func m(_ n: Int, _ text: String, _ cat: Memory.Category, msg: String? = nil, doc: UUID? = nil, conf: Double) -> Memory {
            Memory(id: UUID(uuidString: "AAAAAAAA-0000-4000-8000-00000000000\(n)")!, text: text, category: cat,
                   sourceMessageID: msg.flatMap(UUID.init(uuidString:)), sourceDocumentID: doc, confidence: conf, createdAt: made, updatedAt: made)
        }
        for x in [m(1, "The user is Sam Carter.", .fact, doc: cv.id, conf: 0.7), m(2, "The user lives in Leeds.", .fact, doc: cv.id, conf: 0.7),
                  m(3, "The user lives in the United States.", .fact, msg: "BBBBBBBB-0000-4000-8000-000000000001", conf: 0.6),
                  m(4, "The user's sister is called Ana.", .person, conf: 1),
                  m(5, "The user likes coffee.", .preference, msg: "BBBBBBBB-0000-4000-8000-000000000002", conf: 0.6),
                  m(6, "The user is Long John Silver.", .fact, doc: book.id, conf: 0.7)] { try db.saveMemory(x) }

        let url = try #require(Bundle(for: FixtureAnchor.self).url(forResource: "editor-output", withExtension: "json"))
        let file = try MemoryExchange.decode(try Data(contentsOf: url))
        let plan = MemoryImportPlan.make(file, current: try db.memories(), documents: try db.documents())
        #expect(plan.summary == "1 added, 3 changed, 2 removed, 1 document updated.")
        #expect(Set(plan.removed.map(\.text)) == ["The user lives in Leeds.", "The user lives in the United States."])
        #expect(plan.changed.first { $0.new.text == "The user likes coffee." }?.new.sourceDocumentID == cv.id)
        #expect(plan.added.first?.text == "The user plays five-a-side on Thursdays.")
        #expect(plan.documents.first?.aboutUser == .some(false))
    }
}

/// Finds the test bundle's resources.
final class FixtureAnchor {}
