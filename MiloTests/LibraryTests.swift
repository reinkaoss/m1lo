import Foundation
import PDFKit
import Compression
import Testing
import UIKit
@testable import Milo

private func tempFolder() -> URL {
    let u = FileManager.default.temporaryDirectory.appending(path: "milo-lib-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

/// A text PDF where page n says which planet it's about, plus a couple of findable facts.
private func makePDF(pages: Int, name: String = "Planets.pdf") -> URL {
    let url = tempFolder().appending(path: name)
    let filler = String(repeating: "This sentence is here to make the page realistically long. ", count: 25)
    try? UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).writePDF(to: url) { ctx in
        for i in 1...pages {
            ctx.beginPage()
            var text = "Page \(i). \(filler)"
            if i == 3 { text += " The secret harbour password is LIGHTHOUSE." }
            if i == 87 { text += " Saturn's moon Titan has lakes of liquid methane." }
            (text as NSString).draw(in: CGRect(x: 40, y: 40, width: 532, height: 712),
                                    withAttributes: [.font: UIFont.systemFont(ofSize: 11)])
        }
    }
    return url
}

/// A stand-in embedder: texts about the same topic get the same direction. Topics are word lists.
struct TopicEmbedder: TextEmbedding {
    static let topics: [[String]] = [["harbour", "port", "password", "code", "lighthouse"], ["titan", "saturn", "moon", "methane", "space"],
                                     ["joke", "funny", "laugh"], ["flour", "pancake", "recipe", "cook"]]
    func embed(_ texts: [String], asQuery: Bool) async throws -> [[Float]] {
        texts.map { text in
            let lower = text.lowercased()
            var v = Self.topics.map { words in Float(words.filter(lower.contains).count) } + [0.01]
            if !asQuery { v[v.count - 1] = 0.3 }                      // passages carry other content too
            let length = v.map { $0 * $0 }.reduce(0, +).squareRoot()
            return v.map { $0 / length }
        }
    }
}

/// A picture of text, for OCR.
private func makeImage(_ text: String) -> URL {
    let url = tempFolder().appending(path: "note.png")
    let image = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 300)).image { ctx in
        UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 300))
        (text as NSString).draw(at: CGPoint(x: 40, y: 100), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 64), .foregroundColor: UIColor.black])
    }
    try? image.pngData()?.write(to: url)
    return url
}

struct ChunkerTests {
    @Test func shortTextIsOneChunk() {
        #expect(Chunker.chunks("  Hello there.  ") == ["Hello there."])
        #expect(Chunker.chunks("   ").isEmpty)
    }

    @Test func longTextSplitsAtSentencesWithOverlap() {
        let sentences = (1...200).map { "Sentence number \($0) says something useful." }
        let chunks = Chunker.chunks(sentences.joined(separator: " "))
        #expect(chunks.count > 3)
        #expect(chunks.allSatisfy { $0.count <= Chunker.target + Chunker.overlap + 60 })
        // Every sentence is in some chunk, and neighbouring chunks share text.
        for s in sentences { #expect(chunks.contains { $0.contains(s) }, "lost: \(s)") }
        for (a, b) in zip(chunks, chunks.dropFirst()) {
            // The end of one chunk is repeated at the start of the next.
            let tail = String(a.suffix(60)).split(separator: " ").dropFirst().joined(separator: " ")
            #expect(b.prefix(Chunker.overlap + 20).contains(tail), "no overlap between chunks")
        }
    }

    @Test func aHugeUnbrokenStringIsStillSplit() {
        let chunks = Chunker.chunks(String(repeating: "x", count: 10_000))
        #expect(chunks.count >= 7)
    }
}

@MainActor
struct DocumentStoreTests {
    let db: AppDatabase
    let store: DocumentStore

    init() throws {
        db = try AppDatabase.inMemory()
        store = DocumentStore(db: db, folder: tempFolder())
    }

    @Test func aHundredPagePDFIndexesWithPageCitations() async throws {
        let id = try #require(store.importFile(makePDF(pages: 100)))
        await store.waitForIndexing()
        let doc = try #require(store.documents.first { $0.id == id })
        #expect(doc.status == .ready && doc.pageCount == 100)
        #expect(try db.chunkCount(for: id) >= 100)

        let hits = await store.passages(for: "What lakes does Titan have?")
        #expect(hits.first?.page == 87)
        #expect(hits.first?.title == "Planets")
        let addition = await store.promptAddition(for: "What lakes does Titan have?")
        #expect(addition.context.sources.first?.label == "Planets, page 87")
        #expect(addition.system.contains("[1] (Planets, page 87)"))
        #expect(addition.system.count < DocumentStore.maxContextCharacters + 600)
    }

    /// Knowledge is always on: no button, no special wording, and ordinary chat is left alone.
    @Test func documentsAreUsedOnlyWhenTheyHelp() async throws {
        #expect(store.intercept("Summarise this PDF")?.reply.contains("haven't added any documents") == true)
        #expect(store.intercept("What's the capital of France?") == nil)
        store.importFile(makePDF(pages: 5))
        await store.waitForIndexing()
        // Questions with the document's words find the right passage.
        #expect(await store.passages(for: "What's the harbour password?").first?.page == 3)
        // A question that names the document, or points at one just added, gets its opening pages.
        #expect(await store.passages(for: "Summarise the Planets PDF").first?.page == 1)
        #expect(await store.passages(for: "What is it about?").first?.page == 1)
        #expect(await store.passages(for: "summarise my document").first?.page == 1)
        // Ordinary chat gets no passages at all.
        for q in ["Hey, how are you today?", "What's the boiling point of mercury?", "Tell me a joke", "What's the biggest country in the world?",
                  "Can you make this sentence shorter for me please"] {
            #expect(await store.passages(for: q).isEmpty, "\(q)")
            #expect(await store.promptAddition(for: q).system.isEmpty, "\(q)")
        }
        #expect(await store.promptAddition(for: "harbour password").system.contains("Otherwise answer normally"))
    }

    @Test func pointingAtItOnlyWorksStraightAfterAdding() async throws {
        store.importFile(makePDF(pages: 3))
        await store.waitForIndexing()
        #expect(store.documentAskedAbout("what is this about?") != nil)
        #expect(store.documentAskedAbout("what is this about?", now: Date().addingTimeInterval(3600)) == nil)   // an hour later: just chat
        #expect(store.documentAskedAbout("what's in my documents?", now: Date().addingTimeInterval(3600)) != nil)
    }

    @Test func searchByMeaningFindsPassagesWithoutSharedWords() async throws {
        store.importFile(makePDF(pages: 5))
        await store.waitForIndexing()
        #expect(await store.passages(for: "the code to get into the port").isEmpty)        // no shared words, no embedder yet
        store.embedder = TopicEmbedder()
        await store.waitForEmbedding()
        #expect(try db.chunksMissingEmbedding(limit: 10).isEmpty)                            // every passage now has a vector
        #expect(await store.passages(for: "the code to get into the port").first?.page == 3)
        #expect(await store.passages(for: "Tell me a joke").isEmpty)                        // still nothing for ordinary chat
    }

    @Test func theOriginalFileCanBeRemovedToSaveSpace() async throws {
        store.importFile(makePDF(pages: 5))
        await store.waitForIndexing()
        let doc = try #require(store.documents.first)
        #expect(store.hasOriginal(doc) && doc.bytes > 0)
        store.removeOriginal(doc)
        let after = try #require(store.documents.first)
        #expect(!store.hasOriginal(after) && after.bytes == 0)
        #expect(await store.passages(for: "What's the harbour password?").first?.page == 3)   // still answers from it
    }

    @Test func deletingRemovesFilePassagesAndIndex() async throws {
        let id = try #require(store.importFile(makePDF(pages: 5)))
        await store.waitForIndexing()
        let doc = try #require(store.documents.first)
        let file = try #require(store.fileURL(doc))
        #expect(FileManager.default.fileExists(atPath: file.path))
        store.delete(doc)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try db.chunkCount(for: id) == 0)
        #expect(await store.passages(for: "harbour password").isEmpty)
        #expect(try await db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM chunk_fts WHERE chunk_fts MATCH 'lighthouse'") } == 0)
    }

    @Test func textAndMarkdownAreRead() async throws {
        let folder = tempFolder()
        let md = folder.appending(path: "Recipes.md")
        try "# Pancakes\n\nUse 100 g flour, 2 eggs and 300 ml milk. Rest the batter.".write(to: md, atomically: true, encoding: .utf8)
        store.importFile(md)
        await store.waitForIndexing()
        #expect(store.documents.first?.status == .ready && store.documents.first?.kind == .markdown)
        #expect(await store.passages(for: "how much flour for pancakes").first?.text.contains("100 g flour") == true)
    }

    @Test func photosOfTextAreReadWithOCR() async throws {
        store.importFile(makeImage("Gate code 4721"))
        await store.waitForIndexing()
        let doc = try #require(store.documents.first)
        #expect(doc.status == .ready, "OCR found nothing: \(doc.error ?? "")")
        #expect(await store.passages(for: "gate code").first?.text.contains("4721") == true)
    }

    @Test func unsupportedAndBrokenFilesFailGracefully() async throws {
        let folder = tempFolder()
        let zip = folder.appending(path: "thing.zip")
        try Data([1, 2, 3]).write(to: zip)
        #expect(store.importFile(zip) == nil)
        #expect(store.problem?.contains("PDFs, EPUB books, text, Markdown and images") == true)

        let fakePDF = folder.appending(path: "broken.pdf")
        try Data("not a pdf".utf8).write(to: fakePDF)
        store.importFile(fakePDF)
        await store.waitForIndexing()
        #expect(store.documents.first?.status == .failed)
    }

    @Test func deletingWhileIndexingStopsCleanly() async throws {
        let id = try #require(store.importFile(makePDF(pages: 100)))
        store.delete(try #require(store.documents.first { $0.id == id }))
        await store.waitForIndexing()
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.documents.isEmpty)
        #expect(try db.chunkCount() == 0)
    }

    @Test func documentAnswersCiteTheirSourcesInChat() async throws {
        let provider = ScriptedProvider()
        let app = AppModel(db: db, models: ModelController(library: nil, practice: provider, defaults: UserDefaults(suiteName: UUID().uuidString)!),
                           defaults: UserDefaults(suiteName: UUID().uuidString)!, notifications: FakeNotifications(), safetyDirectory: nil,
                           libraryFolder: tempFolder())
        app.documents.importFile(makePDF(pages: 10))
        await app.documents.waitForIndexing()
        app.chat.send("What is the harbour password?")
        for _ in 0..<30 { await Task.yield() }
        #expect(provider.prompts.last?.system.contains("LIGHTHOUSE") == true)
        provider.token("It's LIGHTHOUSE [1]."); provider.finish()
        await app.chat.waitUntilIdle()
        #expect(app.chat.messages.last?.context?.sources.first?.page == 3)
    }
}

/// Builds a zip in memory, to test EPUB reading. `deflate` compresses entries as real EPUBs do.
func makeZip(_ files: [(name: String, data: Data)], deflate: Bool) -> Data {
    func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)] }
    func le32(_ v: Int) -> [UInt8] { le16(v & 0xffff) + le16((v >> 16) & 0xffff) }
    var out = Data(), central = Data()
    for f in files {
        var body = f.data
        var method = 0
        if deflate, !f.data.isEmpty {
            var buffer = [UInt8](repeating: 0, count: f.data.count + 1024)
            let n = f.data.withUnsafeBytes { src in
                compression_encode_buffer(&buffer, buffer.count, src.bindMemory(to: UInt8.self).baseAddress!, f.data.count, nil, COMPRESSION_ZLIB)
            }
            if n > 0 { body = Data(buffer[0..<n]); method = 8 }
        }
        let name = Array(f.name.utf8)
        let offset = out.count
        out.append(contentsOf: [0x50, 0x4b, 0x03, 0x04] + le16(20) + le16(0) + le16(method) + le16(0) + le16(0) + le32(0)
                   + le32(body.count) + le32(f.data.count) + le16(name.count) + le16(0) + name)
        out.append(body)
        central.append(contentsOf: [0x50, 0x4b, 0x01, 0x02] + le16(20) + le16(20) + le16(0) + le16(method) + le16(0) + le16(0) + le32(0)
                       + le32(body.count) + le32(f.data.count) + le16(name.count) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(offset) + name)
    }
    let start = out.count
    out.append(central)
    out.append(contentsOf: [0x50, 0x4b, 0x05, 0x06] + le16(0) + le16(0) + le16(files.count) + le16(files.count) + le32(central.count) + le32(start) + le16(0))
    return out
}

private func makeEPUB(deflate: Bool) throws -> URL {
    let container = #"<?xml version="1.0"?><container><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#
    let opf = """
        <package><metadata><dc:title>The Glass Harbour &amp; Other Tales</dc:title></metadata>
        <manifest><item id="cover" href="cover.xhtml" media-type="application/xhtml+xml"/>
        <item href="ch%201.xhtml" id="c1" media-type="application/xhtml+xml"/><item id="c2" href="ch2.xhtml" media-type="application/xhtml+xml"/></manifest>
        <spine><itemref idref="cover"/><itemref idref="c1"/><itemref idref="c2"/></spine></package>
        """
    let filler = String(repeating: "<p>The tide came in slowly that evening and the gulls went quiet over the water.</p>", count: 12)
    let ch1 = "<html><head><title>x</title><style>p{color:red}</style></head><body><h1>Chapter One</h1><p>Mara&rsquo;s boat was called the <i>Kittiwake</i>.</p>\(filler)</body></html>"
    let ch2 = "<html><body><h1>Chapter Two</h1><p>The lighthouse keeper hid the brass key under the third stair &#8212; nobody looked there.</p>\(filler)</body></html>"
    let zip = makeZip([("mimetype", Data("application/epub+zip".utf8)), ("META-INF/container.xml", Data(container.utf8)),
                       ("OEBPS/content.opf", Data(opf.utf8)), ("OEBPS/cover.xhtml", Data("<html><body><img src='c.jpg'/></body></html>".utf8)),
                       ("OEBPS/ch 1.xhtml", Data(ch1.utf8)), ("OEBPS/ch2.xhtml", Data(ch2.utf8))], deflate: deflate)
    let url = tempFolder().appending(path: "glass-harbour-\(deflate).epub")
    try zip.write(to: url)
    return url
}

@MainActor
struct BookTests {
    @Test func epubBooksAreReadChapterByChapter() async throws {
        for deflate in [false, true] {
            let db = try AppDatabase.inMemory()
            let store = DocumentStore(db: db, folder: tempFolder())
            store.importFile(try makeEPUB(deflate: deflate))
            await store.waitForIndexing()
            let book = try #require(store.documents.first)
            #expect(book.status == .ready && book.kind == .epub, "deflate \(deflate): \(book.error ?? "")")
            #expect(book.title == "The Glass Harbour & Other Tales")          // the book's own title, not the file name
            let hit = try #require(await store.passages(for: "Where did the lighthouse keeper hide the key?").first)
            #expect(hit.page == 2 && hit.chapters && hit.text.contains("under the third stair \u{2014} nobody"))
            #expect(await store.promptAddition(for: "Where did the keeper hide the key?").context.sources.first?.label
                    == "The Glass Harbour & Other Tales, chapter 2")
            #expect(await store.passages(for: "What was Mara's boat called?").first?.text.contains("Mara\u{2019}s boat was called the Kittiwake") == true)
            #expect(!(await store.passages(for: "Mara boat").first?.text.contains("color:red") ?? true))   // styles and tags stripped
        }
    }

    @Test func aBrokenBookFailsPolitely() async throws {
        let store = DocumentStore(db: try AppDatabase.inMemory(), folder: tempFolder())
        let url = tempFolder().appending(path: "broken.epub")
        try Data("not a zip".utf8).write(to: url)
        store.importFile(url)
        await store.waitForIndexing()
        #expect(store.documents.first?.status == .failed)
    }
}

@MainActor
struct ConversationRecallTests {
    @Test func earlierConversationsAreRecalledWhenTheyClearlyRelate() async throws {
        let provider = ScriptedProvider()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let app = AppModel(db: try AppDatabase.inMemory(), models: ModelController(library: nil, practice: provider, defaults: defaults),
                           defaults: defaults, notifications: FakeNotifications(), safetyDirectory: nil, libraryFolder: tempFolder(),
                           calendarStore: FakeCalendar())
        app.chat.send("For the Lisbon trip we decided on the night train from Madrid")
        for _ in 0..<30 { await Task.yield() }
        provider.token("Good choice, the night train saves a hotel night."); provider.finish()
        await app.chat.waitUntilIdle()

        app.chat.startNewConversation()
        app.chat.send("What did we decide about the Lisbon trip?")
        try await Task.sleep(for: .milliseconds(80))
        let prompt = try #require(provider.prompts.last?.system)
        #expect(prompt.contains("From earlier conversations") && prompt.contains("night train from Madrid"))
        provider.token("The night train from Madrid."); provider.finish()
        await app.chat.waitUntilIdle()

        app.chat.send("Tell me a joke about trains")
        try await Task.sleep(for: .milliseconds(80))
        #expect(provider.prompts.last?.system.contains("From earlier conversations") == false)   // one shared word isn't enough
        provider.finish(); await app.chat.waitUntilIdle()
    }

    @Test func deletedConversationsAreForgotten() throws {
        let db = try AppDatabase.inMemory()
        let c = try db.createConversation()
        _ = try db.appendMessage(to: c.id, role: .user, text: "The Lisbon trip uses the night train", state: .complete)
        #expect(try db.searchMessages("Lisbon night train", excluding: nil, limit: 5).count == 1)
        try db.deleteConversation(c.id)
        #expect(try db.searchMessages("Lisbon night train", excluding: nil, limit: 5).isEmpty)
    }
}

struct RelevanceTests {
    @Test func wordsAndStems() {
        #expect(Relevance.words("What were his latest jobs?") == ["latest", "job"])
        #expect(Relevance.keywordRelevant("latest job experience", "Professional experience: his latest job was at Northwind"))
        #expect(!Relevance.keywordRelevant("make this sentence shorter", "This sentence is here to pad the page"))   // one of three words
        #expect(!Relevance.keywordRelevant("What's the biggest country in the world?", "He travelled the world as a developer"))
        #expect(!Relevance.keywordRelevant("hey how are you", "anything at all"))
    }
}
