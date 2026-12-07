import SwiftUI
import UniformTypeIdentifiers

struct MemoriesView: View {
    let memory: MemoryStore
    var app: AppModel? = nil
    @State private var confirmExport = false
    @State private var exportFile: MemoriesFile?
    @State private var importing = false
    @State private var plan: MemoryImportPlan?
    @State private var exchangeProblem: String?
    @State private var query = ""
    @State private var editing: Memory?
    @State private var adding = false
    @State private var confirmDeleteAll = false

    private var shown: [Memory] { memory.search(query) }

    var body: some View {
        List {
            if query.isEmpty && !memory.suggestions.isEmpty {
                Section {
                    ForEach(memory.suggestions) { m in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(m.text)
                            HStack {
                                Button("Keep", systemImage: "checkmark") { memory.approve(m) }
                                    .buttonStyle(.borderedProminent)
                                Button("Not this", systemImage: "xmark", role: .destructive) { memory.dismiss(m) }
                                    .buttonStyle(.bordered)
                            }
                            .font(.callout)
                        }
                        .padding(.vertical, 4)
                    }
                } header: { Text("Suggested") } footer: {
                    Text("Milo noticed these in your conversations. He only uses them once you keep them.")
                }
            }
            if query.isEmpty {
                ForEach(Memory.Category.allCases, id: \.self) { c in
                    let items = memory.active.filter { $0.category == c }
                    if !items.isEmpty { section(c.label, items) }
                }
            } else {
                section("Results", shown)
            }
        }
        .overlay {
            if memory.all.isEmpty {
                ContentUnavailableView("No memories yet", systemImage: "brain",
                                       description: Text("Milo keeps what you tell him about yourself here, and always has all of it in mind. You can also add one yourself."))
            } else if !query.isEmpty && shown.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, prompt: "Search memories")
        .navigationTitle("Memories")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add memory", systemImage: "plus") { adding = true }
            }
            ToolbarItem(placement: .secondaryAction) {
                Toggle("Learn from chats and documents", isOn: Binding(get: { memory.autoSuggest }, set: { memory.autoSuggest = $0 }))
            }
            if app != nil {
                ToolbarItem(placement: .secondaryAction) {
                    Button("Export for editing", systemImage: "square.and.arrow.up") { confirmExport = true }
                        .disabled(memory.active.isEmpty)
                }
                ToolbarItem(placement: .secondaryAction) {
                    Button("Import edited file", systemImage: "square.and.arrow.down") { importing = true }
                }
            }
            ToolbarItem(placement: .secondaryAction) {
                Button("Delete all memories", systemImage: "trash", role: .destructive) { confirmDeleteAll = true }
                    .disabled(memory.all.isEmpty)
            }
        }
        .sheet(item: $editing) { m in MemoryEditor(memory: m) { memory.update($0) } }
        .sheet(isPresented: $adding) {
            MemoryEditor(memory: Memory(text: "", category: .fact)) { new in
                memory.add(new.text, category: new.category)
            }
        }
        .confirmationDialog("Delete all \(memory.all.count) memories?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) { memory.deleteAll() }
        } message: { Text("Milo will forget everything listed here. This can't be undone.") }
        .confirmationDialog("Export memories for editing?", isPresented: $confirmExport, titleVisibility: .visible) {
            Button("Export") {
                do { exportFile = MemoriesFile(data: try app?.exportMemories() ?? Data()) }
                catch { exchangeProblem = error.localizedDescription }
            }
        } message: {
            Text("Saves \(memory.active.count == 1 ? "your memory" : "your \(memory.active.count) memories") to a JSON file. Open it on a computer with Milo's memory editor, then import it back here.\n\nUnlike a backup, the file isn't encrypted: anyone with it can read your memories. Delete it once you've imported it.")
        }
        .fileExporter(isPresented: Binding(get: { exportFile != nil }, set: { if !$0 { exportFile = nil } }),
                      document: exportFile, contentType: .json, defaultFilename: MemoriesFile.defaultName()) { result in
            if case .failure(let e) = result { exchangeProblem = e.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do { plan = try app?.planImport(result.get()) }
            catch { exchangeProblem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
        .sheet(item: Binding(get: { plan.map(PlanBox.init) }, set: { if $0 == nil { plan = nil } })) { box in
            ImportPreview(plan: box.plan) {
                app?.applyImport(box.plan)
                plan = nil
            } cancel: { plan = nil }
        }
        .alert("Export or import", isPresented: Binding(get: { exchangeProblem != nil }, set: { if !$0 { exchangeProblem = nil } })) {
            Button("OK") {}
        } message: { Text(exchangeProblem ?? "") }
        .alert("Memories", isPresented: Binding(get: { memory.problem != nil }, set: { if !$0 { memory.problem = nil } })) {
            Button("OK") {}
        } message: { Text(memory.problem ?? "") }
    }

    private func section(_ title: String, _ items: [Memory]) -> some View {
        Section(title) {
            ForEach(items) { m in
                Button { editing = m } label: {
                    HStack {
                        Text(m.text).foregroundStyle(.primary)
                        Spacer()
                        if m.status == .suggested { Text("Suggested").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .swipeActions {
                    Button("Delete", role: .destructive) { memory.delete(m) }
                }
            }
        }
    }
}

private struct MemoryEditor: View {
    @State var memory: Memory
    let save: (Memory) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("What should Milo remember?", text: $memory.text, axis: .vertical)
                    .lineLimit(2...6)
                Picker("Kind", selection: $memory.category) {
                    ForEach(Memory.Category.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            .navigationTitle(memory.text.isEmpty ? "New memory" : "Memory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(memory); dismiss() }
                        .disabled(memory.text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Export and import

struct MemoriesFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }

    /// "Milo memories 02-12-2026"
    static func defaultName(_ date: Date = .now) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB"); f.dateFormat = "dd-MM-yyyy"
        return "Milo memories \(f.string(from: date))"
    }
}

private struct PlanBox: Identifiable {
    let plan: MemoryImportPlan
    var id: String { plan.summary + "\(plan.added.count)-\(plan.changed.count)-\(plan.removed.count)" }
}

/// What an import will change, shown before anything is changed.
private struct ImportPreview: View {
    let plan: MemoryImportPlan
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(plan.summary).font(.headline)
                    if plan.unchanged > 0 { Text("\(plan.unchanged) stay as they are.").foregroundStyle(.secondary) }
                    ForEach(plan.notes, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
                }
                if !plan.added.isEmpty {
                    Section("Added") { ForEach(plan.added) { Label($0.text, systemImage: "plus.circle").foregroundStyle(.green) } }
                }
                if !plan.changed.isEmpty {
                    Section("Changed") {
                        ForEach(plan.changed, id: \.new.id) { c in
                            VStack(alignment: .leading, spacing: 4) {
                                if c.old.text != c.new.text {
                                    Text(c.old.text).strikethrough().foregroundStyle(.secondary)
                                    Text(c.new.text)
                                } else {
                                    Text(c.new.text)
                                    Text(c.old.category != c.new.category ? "Now under \u{201C}\(c.new.category.label)\u{201D}" : "Source changed")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if !plan.removed.isEmpty {
                    Section("Removed") { ForEach(plan.removed) { Label($0.text, systemImage: "minus.circle").foregroundStyle(.red) } }
                }
                if !plan.documents.isEmpty {
                    Section("Documents") {
                        ForEach(plan.documents, id: \.id) { d in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(d.newTitle ?? d.title)
                                if d.newTitle != nil { Text("Renamed from \u{201C}\(d.title)\u{201D}").font(.caption).foregroundStyle(.secondary) }
                                if let about = d.aboutUser {
                                    Text(about == true ? "Marked as about you" : about == false ? "Marked as not about you" : "To be read again for facts")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Import memories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
                ToolbarItem(placement: .confirmationAction) { Button("Import", action: confirm).disabled(plan.isEmpty) }
            }
        }
    }
}
