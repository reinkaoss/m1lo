import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    let store: DocumentStore
    let modelBytes: Int
    @State private var importing = false
    @State private var pendingDelete: LibraryDocument?
    @State private var freeBytes: Int?

    static let types: [UTType] = [.pdf, .epub, .plainText, .text, UTType(filenameExtension: "md") ?? .text, .image]

    var body: some View {
        List {
            Section {
                ForEach(store.documents) { d in row(d) }
            } footer: {
                Text("Milo uses these whenever they help answer you; there\u{2019}s nothing to switch on. Text is read on this iPhone, including scanned pages and photos. Swipe a document to remove its original file and keep only what Milo read, which saves space.")
            }
            Section("Storage") {
                LabeledContent("Documents", value: bytes(store.totalBytes))
                LabeledContent("Models", value: bytes(modelBytes))
                if let freeBytes { LabeledContent("Free on this iPhone", value: bytes(freeBytes)) }
            }
        }
        .overlay {
            if store.documents.isEmpty {
                ContentUnavailableView("No documents", systemImage: "books.vertical",
                                       description: Text("Add books (EPUB or PDF), documents, text, Markdown or photos of pages."))
            }
        }
        .navigationTitle("Library")
        .toolbar { Button("Add documents", systemImage: "plus") { importing = true } }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.types, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): store.importFiles(urls)
            case .failure(let e): store.problem = e.localizedDescription
            }
        }
        .confirmationDialog("Delete this document?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { d in
            Button("Delete \(d.title)", role: .destructive) { store.delete(d) }
        } message: { _ in Text("Milo will no longer be able to find anything from it.") }
        .alert("Library", isPresented: Binding(get: { store.problem != nil }, set: { if !$0 { store.problem = nil } })) {
            Button("OK") {}
        } message: { Text(store.problem ?? "") }
        .task {
            freeBytes = (try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage.map(Int.init)
        }
    }

    private func row(_ d: LibraryDocument) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(d.title).lineLimit(2)
            switch d.status {
            case .indexing:
                ProgressView(value: store.progress[d.id] ?? 0) { Text("Reading…").font(.caption) }
            case .ready:
                Text("\(d.kind.label) · \(d.kind == .pdf ? "\(d.pageCount) pages · " : d.kind == .epub ? "\(d.pageCount) chapters · " : "")\(d.bytes > 0 ? bytes(d.bytes) : "original removed")")
                    .font(.caption).foregroundStyle(.secondary)
            case .failed:
                Label(d.error ?? "Couldn't read this file", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .swipeActions {
            Button("Delete", role: .destructive) { pendingDelete = d }
            if d.status == .ready, d.bytes > 0 { Button("Remove original") { store.removeOriginal(d) }.tint(.indigo) }
        }
    }

    private func bytes(_ b: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .file) }
}
