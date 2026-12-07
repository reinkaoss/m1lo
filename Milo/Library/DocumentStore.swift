import AIEngine
import Foundation
import GRDB
import Observation

struct LibraryDocument: Identifiable, Hashable, Sendable {
    enum Status: String, Sendable { case indexing, ready, failed }
    let id: UUID
    var title: String
    var fileName: String
    var kind: DocumentText.Kind
    var bytes: Int
    var pageCount: Int
    var status: Status
    var error: String?
    let addedAt: Date
    var chunkCount = 0
    /// Is it about the user themselves (their CV)? nil until Milo has read it for facts.
    var aboutUser: Bool?
}

struct Passage: Hashable, Sendable {
    var documentID: UUID
    var title: String
    var page: Int?
    var text: String
    /// True when `page` counts chapters (EPUB), not pages.
    var chapters = false
}

extension AppDatabase {
    func documents() throws -> [LibraryDocument] {
        try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT d.*, (SELECT COUNT(*) FROM chunk c WHERE c.documentId = d.id) AS chunkCount
                FROM document d ORDER BY d.addedAt DESC
                """).map { r in
                LibraryDocument(id: UUID(uuidString: r["id"]) ?? UUID(), title: r["title"], fileName: r["fileName"],
                                kind: DocumentText.Kind(rawValue: r["kind"]) ?? .text, bytes: r["bytes"], pageCount: r["pageCount"],
                                status: LibraryDocument.Status(rawValue: r["status"]) ?? .failed, error: r["error"],
                                addedAt: Date(timeIntervalSinceReferenceDate: r["addedAt"]), chunkCount: r["chunkCount"],
                                aboutUser: r["aboutUser"])
            }
        }
    }

    func insertDocument(_ d: LibraryDocument) throws {
        try writer.write { db in
            try db.execute(sql: """
                INSERT INTO document (id, title, fileName, kind, bytes, pageCount, status, error, addedAt) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [d.id.uuidString, d.title, d.fileName, d.kind.rawValue, d.bytes, d.pageCount, d.status.rawValue,
                                 d.error, d.addedAt.timeIntervalSinceReferenceDate])
        }
    }

    func setDocumentAboutUser(_ id: UUID, _ about: Bool?) throws {
        try writer.write { db in try db.execute(sql: "UPDATE document SET aboutUser = ? WHERE id = ?", arguments: [about, id.uuidString]) }
    }

    func setDocumentStatus(_ id: UUID, _ status: LibraryDocument.Status, error: String? = nil, pageCount: Int? = nil) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE document SET status = ?, error = ?, pageCount = COALESCE(?, pageCount) WHERE id = ?",
                           arguments: [status.rawValue, error, pageCount, id.uuidString])
        }
    }

    func addChunks(_ texts: [String], to document: UUID, page: Int?, startingAt ordinal: Int) throws {
        try writer.write { db in
            for (i, t) in texts.enumerated() {
                try db.execute(sql: "INSERT INTO chunk (documentId, ordinal, page, text) VALUES (?, ?, ?, ?)",
                               arguments: [document.uuidString, ordinal + i, page, t])
            }
        }
    }

    func setDocumentBytes(_ id: UUID, _ bytes: Int) throws {
        try writer.write { db in try db.execute(sql: "UPDATE document SET bytes = ? WHERE id = ?", arguments: [bytes, id.uuidString]) }
    }

    func setDocumentTitle(_ id: UUID, _ title: String) throws {
        try writer.write { db in try db.execute(sql: "UPDATE document SET title = ? WHERE id = ?", arguments: [title, id.uuidString]) }
    }

    func deleteDocument(_ id: UUID) throws {
        try writer.write { db in try db.execute(sql: "DELETE FROM document WHERE id = ?", arguments: [id.uuidString]) }
    }

    /// Best-matching passages from ready documents.
    func searchPassages(_ query: String, limit: Int) throws -> [Passage] {
        guard let match = Self.ftsQuery(query) else { return [] }
        return try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT c.documentId, c.page, c.text, d.title, d.kind FROM chunk_fts
                JOIN chunk c ON c.id = chunk_fts.rowid JOIN document d ON d.id = c.documentId
                WHERE chunk_fts MATCH ? AND d.status = 'ready'
                ORDER BY bm25(chunk_fts) LIMIT ?
                """, arguments: [match, limit]).map(Self.passage)
        }
    }

    /// The first passages of one document, in order.
    func openingPassages(of document: UUID, limit: Int) throws -> [Passage] {
        try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT c.documentId, c.page, c.text, d.title, d.kind FROM chunk c JOIN document d ON d.id = c.documentId
                WHERE c.documentId = ? AND d.status = 'ready' ORDER BY c.ordinal LIMIT ?
                """, arguments: [document.uuidString, limit]).map(Self.passage)
        }
    }

    func chunkIDs(of documents: [UUID]) throws -> [Int64] {
        guard !documents.isEmpty else { return [] }
        return try writer.read { db in
            try Int64.fetchAll(db, sql: "SELECT id FROM chunk WHERE documentId IN (\(documents.map { _ in "?" }.joined(separator: ",")))",
                               arguments: StatementArguments(documents.map(\.uuidString)))
        }
    }

    func chunkCount(for document: UUID? = nil) throws -> Int {
        try writer.read { db in
            if let document { try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM chunk WHERE documentId = ?", arguments: [document.uuidString]) ?? 0 }
            else { try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM chunk") ?? 0 }
        }
    }
}

/// The user's document library: import, indexing, retrieval for chat, and deletion.
@MainActor @Observable
final class DocumentStore {
    private(set) var documents: [LibraryDocument] = []
    /// 0...1 per document while it's being indexed.
    private(set) var progress: [UUID: Double] = [:]
    var problem: String?

    /// Retrieval limits: what goes into a prompt.
    static let maxPassages = 4
    static let maxContextCharacters = 4_800   // about 1,200 tokens: small models lose the question with more

    let folder: URL?
    private let db: AppDatabase?
    private var jobs: [UUID: Task<Void, Never>] = [:]

    init(db: AppDatabase?, folder: URL? = DocumentStore.standardFolder()) {
        self.db = db
        self.folder = folder
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        reload()
        // Indexing interrupted by a crash or force-quit: mark failed so it can be retried.
        for d in documents where d.status == .indexing {
            try? db?.setDocumentStatus(d.id, .failed, error: "Indexing was interrupted. Delete and add it again.")
        }
        reload()
    }

    static func standardFolder() -> URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "Library", directoryHint: .isDirectory)
    }

    func reload() {
        do { documents = try db?.documents() ?? [] } catch { problem = error.localizedDescription }
    }

    var ready: [LibraryDocument] { documents.filter { $0.status == .ready } }
    var totalBytes: Int { documents.map(\.bytes).reduce(0, +) }

    func fileURL(_ d: LibraryDocument) -> URL? { folder?.appending(path: d.fileName) }

    // MARK: Import

    /// Called after the user adds documents.
    var onAdded: (() -> Void)?
    /// Called when a document has been read and can be asked about.
    var onReady: (() -> Void)?
    /// Documents that are about the user themselves (their CV). Questions about the user are answered from these.
    var personal: Set<UUID> { Set(documents.filter { $0.aboutUser == true }.map(\.id)) }

    /// Marks a document as about the user or not (nil: read it again for facts).
    func setAboutUser(_ id: UUID, _ about: Bool?) {
        do { try db?.setDocumentAboutUser(id, about) } catch { problem = error.localizedDescription }
        reload()
    }

    func rename(_ id: UUID, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        do { try db?.setDocumentTitle(id, String(t.prefix(200))) } catch { problem = error.localizedDescription }
        reload()
    }

    func importFiles(_ urls: [URL]) {
        let added = urls.compactMap { importFile($0) }
        if !added.isEmpty { onAdded?() }
    }

    @discardableResult
    func importFile(_ source: URL) -> UUID? {
        guard let db, let folder else { return nil }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        guard let kind = DocumentText.Kind.from(fileExtension: source.pathExtension) else {
            problem = "Milo can read PDFs, EPUB books, text, Markdown and images. \u{201C}\(source.lastPathComponent)\u{201D} isn't one of those."
            return nil
        }
        let id = UUID()
        let fileName = "\(id.uuidString).\(source.pathExtension.lowercased())"
        let dest = folder.appending(path: fileName)
        do {
            try FileManager.default.copyItem(at: source, to: dest)
            let bytes = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let doc = LibraryDocument(id: id, title: source.deletingPathExtension().lastPathComponent, fileName: fileName, kind: kind,
                                      bytes: bytes, pageCount: DocumentText.pageCount(dest, kind: kind), status: .indexing, addedAt: .now)
            try db.insertDocument(doc)
            reload()
            index(doc, at: dest)
            return id
        } catch {
            try? FileManager.default.removeItem(at: dest)
            problem = error.localizedDescription
            return nil
        }
    }

    private func index(_ doc: LibraryDocument, at url: URL) {
        guard let db else { return }
        progress[doc.id] = 0
        let total = max(doc.pageCount, 1)
        jobs[doc.id] = Task {
            let result: Result<Int, Error> = await Task.detached(priority: .utility) {
                var ordinal = 0
                var pages = 0
                do {
                    try DocumentText.extract(url, kind: doc.kind) { page in
                        try Task.checkCancellation()
                        let pieces = Chunker.chunks(page.text)
                        try db.addChunks(pieces, to: doc.id, page: page.number, startingAt: ordinal)
                        ordinal += pieces.count
                        pages += 1
                        let p = Double(pages) / Double(total)
                        Task { @MainActor in self.progress[doc.id] = p }
                    }
                    return ordinal > 0 ? .success(pages) : .failure(DocumentText.Failure.empty)
                } catch { return .failure(error) }
            }.value
            progress[doc.id] = nil
            jobs[doc.id] = nil
            switch result {
            case .success(let pages):
                try? db.setDocumentStatus(doc.id, .ready, pageCount: doc.kind == .pdf || doc.kind == .epub ? pages : nil)
                if doc.kind == .epub, let title = EPUB.title(of: url) { try? db.setDocumentTitle(doc.id, title) }
            case .failure(let e) where e is CancellationError:
                return   // deleted while indexing; delete() already cleaned up
            case .failure(let e):
                try? db.setDocumentStatus(doc.id, .failed, error: (e as? LocalizedError)?.errorDescription ?? e.localizedDescription)
            }
            reload()
            embedPending()
            if case .success = result { onReady?() }
        }
    }

    /// For tests.
    func waitForIndexing() async { for job in jobs.values { await job.value } }

    // MARK: Delete

    /// Removes the file, its passages and its index entries.
    func delete(_ d: LibraryDocument) {
        jobs[d.id]?.cancel()
        jobs[d.id] = nil
        progress[d.id] = nil
        do {
            try db?.deleteDocument(d.id)
            if let url = fileURL(d) { try? FileManager.default.removeItem(at: url) }
        } catch { problem = error.localizedDescription }
        reload()
    }

    // MARK: Originals

    /// Deletes the original file but keeps what Milo read from it, to save space.
    func removeOriginal(_ d: LibraryDocument) {
        guard d.status == .ready, let url = fileURL(d) else { return }
        try? FileManager.default.removeItem(at: url)
        try? db?.setDocumentBytes(d.id, 0)
        reload()
    }

    func hasOriginal(_ d: LibraryDocument) -> Bool {
        fileURL(d).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    // MARK: Search by meaning

    /// Set once an embedding model is available. Passages without vectors are filled in quietly.
    var embedder: (any TextEmbedding)? { didSet { vectors = nil; embedPending() } }
    private var vectors: [(id: Int64, vector: [Float])]?
    private var embedding: Task<Void, Never>?

    /// Gives every passage a vector, a few at a time, so it never holds the model for long.
    func embedPending() {
        guard embedding == nil, let db, let embedder else { return }
        embedding = Task { [weak self] in
            while !Task.isCancelled, let batch = try? db.chunksMissingEmbedding(limit: 16), !batch.isEmpty {
                guard let made = try? await embedder.embed(batch.map(\.text), asQuery: false), made.count == batch.count else { break }
                try? db.setEmbeddings(zip(batch, made).map { ($0.0.id, $0.1) })
                self?.vectors = nil
            }
            self?.embedding = nil
        }
    }

    /// For tests.
    func waitForEmbedding() async { await embedding?.value }

    private func passagesByMeaning(_ question: String) async -> [Passage] {
        guard let db, let embedder, let q = try? await embedder.embed([question], asQuery: true).first else { return [] }
        if vectors == nil { vectors = (try? db.allEmbeddings()) ?? [] }
        let best = (vectors ?? []).map { (id: $0.id, score: Relevance.dot(q, $0.vector)) }
            .filter { $0.score >= Relevance.meaningThreshold }
            .sorted { $0.score > $1.score }
            .prefix(Self.maxPassages)
        return (try? db.passages(ids: best.map(\.id))) ?? []
    }

    // MARK: Chat

    /// What Milo should read to answer this, if anything. Knowledge is always on, so the bar is relevance:
    /// passages that match the question's meaning or its key words, or the document the question names.
    /// Ordinary chat gets nothing.
    func passages(for question: String) async -> [Passage] {
        guard !ready.isEmpty else { return [] }
        // "What was my first job?" is about the user: only their own papers can answer it, never a novel that
        // happens to share a word. Those papers are short, so the closest passages are shown even on a weak match.
        if MemoryPrompts.isAboutTheUser(question), !Self.isAboutDocuments(question) {
            return await personalPassages(for: question)
        }
        let asked = Relevance.words(question)
        let telling = (try? db?.informativeWords(asked)) ?? asked
        // In a long book something always scores close to any sentence by meaning alone ("Gosh" found a page
        // of The Lord of the Rings), so a passage from one must also share a telling word. Short notes needn't.
        let long = Set(ready.filter { $0.pageCount > Self.shortDocumentPages }.map(\.id))
        var hits = await passagesByMeaning(question).filter { p in
            guard long.contains(p.documentID) else { return true }
            let words = Set(Relevance.words(p.text))
            return telling.contains { $0.count >= 4 && words.contains($0) }
        }
        let byWords = ((try? db?.searchPassages(question, limit: Self.maxPassages * 3)) ?? [])
            .filter { Relevance.keywordRelevant(words: telling, $0.text) }
        for p in byWords where !hits.contains(p) { hits.append(p) }
        if hits.isEmpty, let doc = documentAskedAbout(question) {
            hits = (try? db?.openingPassages(of: doc.id, limit: Self.maxPassages)) ?? []
        }
        var used = 0
        var out: [Passage] = []
        for p in hits where out.count < Self.maxPassages && !out.contains(p) {
            guard used + p.text.count <= Self.maxContextCharacters else { continue }
            used += p.text.count
            out.append(p)
        }
        return out
    }

    static let maxPersonalPassages = 2
    static let shortDocumentPages = 20

    private func personalPassages(for question: String) async -> [Passage] {
        let mine = ready.filter { personal.contains($0.id) }
        guard let db, !mine.isEmpty else { return [] }
        let ids = Set((try? db.chunkIDs(of: mine.map(\.id))) ?? [])
        if let embedder, let q = try? await embedder.embed([question], asQuery: true).first {
            if vectors == nil { vectors = (try? db.allEmbeddings()) ?? [] }
            let best = (vectors ?? []).filter { ids.contains($0.id) }.map { (id: $0.id, score: Relevance.dot(q, $0.vector)) }
                .sorted { $0.score > $1.score }.prefix(Self.maxPersonalPassages)
            if !best.isEmpty { return (try? db.passages(ids: best.map(\.id))) ?? [] }
        }
        let byWords = ((try? db.searchPassages(question, limit: 12)) ?? []).filter { personal.contains($0.documentID) }
        if !byWords.isEmpty { return Array(byWords.prefix(Self.maxPersonalPassages)) }
        return (try? db.openingPassages(of: mine[0].id, limit: Self.maxPersonalPassages)) ?? []
    }

    /// The document a question is about when it names no content: "summarise my CV", "what's in that PDF?",
    /// or "summarise this" straight after adding one.
    func documentAskedAbout(_ question: String, now: Date = .now) -> LibraryDocument? {
        let words = Set(Relevance.words(question))
        if let named = ready.first(where: { d in Relevance.words(d.title).contains(where: words.contains) }) { return named }
        guard let latest = ready.max(by: { $0.addedAt < $1.addedAt }) else { return nil }
        if Self.isAboutDocuments(question) { return latest }
        let justAdded = now.timeIntervalSince(latest.addedAt) < 15 * 60
        // "Summarise it", "what is this about?", "what does it say?": but not "make this sentence shorter".
        let pointsAtIt = question.lowercased().range(
            of: #"\bsummar\w*\b|\bwhat('?s| is| does| did) (this|it|that)\b|\b(this|it|that) (about|say|says|mean|means|contain|contains)\b|\b(about|in|from) (this|it|that)\s*[?.!]*$"#,
            options: .regularExpression) != nil
        return justAdded && pointsAtIt ? latest : nil
    }

    static func isAboutDocuments(_ text: String) -> Bool {
        text.lowercased().range(of: #"\b(documents?|docs?|pdfs?|files?|books?|cv|resume|résumé|article|paper|report|attachment|screenshot|notes)\b"#,
                                options: .regularExpression) != nil
    }

    /// A question about documents when there are none ready: say so rather than letting the model guess.
    func intercept(_ text: String) -> Interception? {
        guard ready.isEmpty, text.lowercased().range(of: #"\bmy (documents?|docs?|pdfs?|files?|books?)\b|\b(this|the|that) (document|doc|pdf|file|book)\b"#,
                                                     options: .regularExpression) != nil else { return nil }
        return Interception(reply: documents.isEmpty
            ? "You haven't added any documents yet. Add them in Settings \u{2192} Library, then ask away."
            : "Your documents are still being read. Give it a moment and ask again.")
    }

    func promptAddition(for text: String) async -> PromptAddition {
        let found = await passages(for: text)
        guard !found.isEmpty else { return PromptAddition() }
        let sources = found.enumerated().map { i, p in
            SourceRef(number: i + 1, documentID: p.documentID, title: p.title, page: p.page, excerpt: p.text, chapters: p.chapters ? true : nil)
        }
        let block = sources.map { "[\($0.number)] (\($0.label))\n\($0.excerpt)" }.joined(separator: "\n\n")
        if MemoryPrompts.isAboutTheUser(text), found.allSatisfy({ personal.contains($0.documentID) }) {
            return PromptAddition(system: MemoryPrompts.personalPassages(block), context: MessageContext(sources: sources))
        }
        return PromptAddition(
            system: """
                Passages from documents the user added (for example their CV or notes). They are not about you: \
                talk about them in the third person ("the CV says…"). If the question is about them, answer from \
                these passages; if they don't contain the answer, say so. Otherwise answer normally.

                \(block)
                """,
            context: MessageContext(sources: sources))
    }
}
