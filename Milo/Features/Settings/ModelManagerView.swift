import AIEngine
import SwiftUI
import UniformTypeIdentifiers

struct ModelManagerView: View {
    let models: ModelController
    let chat: ChatStore
    let kokoro: KokoroLibrary
    @State private var importing = false
    @State private var pendingDelete: InstalledModel?
    @State private var availableNow: Int?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            brainSection
            if !models.waiting.isEmpty { waitingSection }
            voiceSection
            Section {
                switch models.activity {
                case .importing(let p): progressRow("Copying model\u{2026}", p)
                case .installing(let p): progressRow("Installing model\u{2026}", p)
                case .verifying(let p): progressRow("Checking files\u{2026}", p)
                case .loading: HStack { ProgressView(); Text("Loading model\u{2026}") }
                case .idle:
                    Button("Look in Milo\u{2019}s folder again", systemImage: "arrow.clockwise") { models.refresh(); kokoro.refresh() }
                    Button("Pick a folder instead\u{2026}", systemImage: "folder.badge.plus") { importing = true }
                }
            } header: { Text("Add a model") } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Easiest: in the Files app, move the model folder (for example Qwen3.5-2B-MLX-4bit, with config.json, the .safetensors weights and tokenizer.json inside) into Milo\u{2019}s Models folder, then come back here and tap Install. Milo moves it in, so it isn\u{2019}t stored twice. The Kokoro voice folder (Kokoro-82M) goes in the same place.")
                    Text("Milo\u{2019}s Models folder is On My iPhone \u{203A} Milo \u{203A} Models. If you run Milo inside LiveContainer, it\u{2019}s inside LiveContainer\u{2019}s Data folder instead:")
                    if let folder = models.dropFolder {
                        Text(Self.shortPath(folder)).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    Text("Milo never downloads anything, and models aren\u{2019}t included in backups.")
                }
            }
            diagnosticsSection
        }
        .navigationTitle("Model")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder, .item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): models.importPicked(urls)
            case .failure(let e): models.problem = e.localizedDescription
            }
        }
        .confirmationDialog("Delete this model?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { m in
            Button("Delete \(m.name)", role: .destructive) { models.delete(m) }
        } message: { m in
            Text("This frees \(ByteCountFormatter.string(fromByteCount: Int64(m.totalBytes), countStyle: .file)). Your conversations aren't affected. You'd need to import it again to use it.")
        }
        .alert("Model", isPresented: Binding(get: { models.problem != nil }, set: { if !$0 { models.problem = nil } })) {
            Button("OK") {}
        } message: { Text(models.problem ?? "") }
        .onChange(of: scenePhase) { _, phase in if phase == .active { models.refresh(); kokoro.refresh() } }   // back from Files
        .refreshable { models.refresh(); kokoro.refresh() }
        .alert("Voice", isPresented: Binding(get: { kokoro.problem != nil }, set: { if !$0 { kokoro.problem = nil } })) {
            Button("OK") {}
        } message: { Text(kokoro.problem ?? "") }
        .task {
            models.refresh()
            kokoro.refresh()
            availableNow = models.availableMemoryNow
            await models.refreshDiagnostics()
        }
    }

    // MARK: Sections

    private var brainSection: some View {
        Section {
            choiceRow(title: "Practice brain", detail: "Built in. Canned replies, for testing.", selected: models.activeID == nil) {
                models.select(nil)
            }
            ForEach(models.installed) { m in
                choiceRow(title: m.name, detail: "\(m.summary) · imported \(m.importedAt.formatted(date: .numeric, time: .omitted))",
                          selected: models.activeID == m.id) { models.select(m) }
                    .swipeActions {
                        Button("Delete", role: .destructive) { pendingDelete = m }
                        Button("Verify") { models.verify(m) }.tint(.blue)
                    }
                    .contextMenu {
                        Button("Verify files", systemImage: "checkmark.shield") { models.verify(m) }
                        Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = m }
                    }
            }
        } header: { Text("Milo's brain") } footer: {
            if models.isSimulator { Text("The simulator can't run real models; use an iPhone.") }
        }
        .disabled(models.isBusy || chat.phase != .idle)
    }

    private var diagnosticsSection: some View {
        Section {
            LabeledContent("Free memory now", value: bytes(availableNow))
            LabeledContent("Free memory at launch", value: bytes(models.launchAvailableMemory))
            if let d = models.diagnostics {
                LabeledContent("Model loaded", value: d.isLoaded ? "Yes" : "No")
                if let s = d.loadSeconds { LabeledContent("Load time", value: String(format: "%.1f s", s)) }
                LabeledContent("Model memory in use", value: bytes(d.activeMemoryBytes))
            }
            if let s = chat.lastStats {
                LabeledContent("Last reply speed", value: String(format: "%.1f tokens/s", s.tokensPerSecond))
                LabeledContent("Last reply", value: "\(s.promptTokens) prompt, \(s.generatedTokens) generated")
                if let peak = s.peakMemoryBytes { LabeledContent("Peak memory", value: bytes(peak)) }
            }
            if models.active != nil {
                HStack {
                    Button("Load now") { models.preload() }
                    Spacer()
                    Button("Unload") { models.unload() }
                }
                .buttonStyle(.borderless)
                .disabled(models.isBusy || chat.phase != .idle)
            }
            Button("Refresh") {
                availableNow = models.availableMemoryNow
                Task { await models.refreshDiagnostics() }
            }
        } header: { Text("Diagnostics") } footer: {
            Text("With the increased memory limit active, free memory at launch is much higher (roughly 6 GB rather than 3 GB on recent iPhones). Speeds are measured on this phone.")
        }
    }

    private var waitingSection: some View {
        Section {
            ForEach(models.waiting, id: \.self) { folder in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(folder.lastPathComponent)
                        Text("In Milo\u{2019}s folder").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Install") { models.installWaiting(folder) }
                        .buttonStyle(.borderedProminent)
                        .disabled(models.isBusy || chat.phase != .idle)
                }
            }
        } header: { Text("Ready to install") }
    }

    /// The optional Kokoro voice: installed from the same folder as models.
    @ViewBuilder private var voiceSection: some View {
        if kokoro.isInstalled {
            Section {
                LabeledContent("Kokoro voice", value: "Installed")
                Button("Delete Kokoro voice", systemImage: "trash", role: .destructive) { kokoro.delete() }
            } header: { Text("Milo\u{2019}s voice") } footer: {
                Text("Choose a Kokoro voice in Settings \u{2192} Voice. Deleting it frees about 340 MB.")
            }
        } else if let folder = kokoro.waiting {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(folder.lastPathComponent)
                        Text("Kokoro voice, in Milo\u{2019}s folder").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if kokoro.activity == .installing { ProgressView() } else {
                        Button("Install") { Task { await kokoro.install() } }.buttonStyle(.borderedProminent)
                    }
                }
            } header: { Text("Voice ready to install") } footer: {
                Text("Milo checks the file is the genuine Kokoro model, then moves it in.")
            }
        }
    }

    /// The part of the path after the app's container, e.g. "\u{2026}/Application/1A2B\u{2026}/Documents/Models".
    static func shortPath(_ url: URL) -> String {
        let parts = url.standardizedFileURL.pathComponents
        guard let i = parts.lastIndex(of: "Application"), i + 1 < parts.count else { return url.path }
        return "\u{2026}/" + parts[i...].joined(separator: "/")
    }

    // MARK: Pieces

    private func choiceRow(title: String, detail: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func progressRow(_ label: String, _ p: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label)
                Spacer()
                Button("Cancel", role: .cancel) { models.cancelWork() }.buttonStyle(.borderless)
            }
            ProgressView(value: p)
            Text("\(Int(p * 100))%").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func bytes(_ b: Int?) -> String {
        guard let b else { return models.isSimulator ? "Not available in simulator" : "Not reported" }
        return ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .memory)
    }
}
