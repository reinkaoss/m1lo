import SwiftUI

struct MemoriesView: View {
    let memory: MemoryStore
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
                let pinned = memory.active.filter(\.pinned)
                if !pinned.isEmpty { section("Pinned", pinned) }
                ForEach(Memory.Category.allCases, id: \.self) { c in
                    let items = memory.active.filter { !$0.pinned && $0.category == c }
                    if !items.isEmpty { section(c.label, items) }
                }
            } else {
                section("Results", shown)
            }
        }
        .overlay {
            if memory.all.isEmpty {
                ContentUnavailableView("No memories yet", systemImage: "brain",
                                       description: Text("Tell Milo \u{201C}remember that…\u{201D} in chat, or add one here."))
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
                Toggle("Suggest from chats", isOn: Binding(get: { memory.autoSuggest }, set: { memory.autoSuggest = $0 }))
            }
            ToolbarItem(placement: .secondaryAction) {
                Button("Delete all memories", systemImage: "trash", role: .destructive) { confirmDeleteAll = true }
                    .disabled(memory.all.isEmpty)
            }
        }
        .sheet(item: $editing) { m in MemoryEditor(memory: m) { memory.update($0) } }
        .sheet(isPresented: $adding) {
            MemoryEditor(memory: Memory(text: "", category: .fact)) { new in
                if let m = memory.add(new.text, category: new.category), new.pinned { memory.togglePin(m) }
            }
        }
        .confirmationDialog("Delete all \(memory.all.count) memories?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) { memory.deleteAll() }
        } message: { Text("Milo will forget everything listed here. This can't be undone.") }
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
                        if m.pinned { Image(systemName: "pin.fill").foregroundStyle(.orange).accessibilityLabel("Pinned") }
                    }
                }
                .swipeActions {
                    Button("Delete", role: .destructive) { memory.delete(m) }
                    Button(m.pinned ? "Unpin" : "Pin") { memory.togglePin(m) }.tint(.orange)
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
                Toggle("Pinned (always in mind)", isOn: $memory.pinned)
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
