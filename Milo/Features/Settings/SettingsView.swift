import SwiftUI
import UniformTypeIdentifiers

/// A file for the Files app.
struct BackupFile: FileDocument {
    static var readableContentTypes: [UTType] { [.item] }
    static let contentType = UTType(exportedAs: "uk.victor.milo.backup", conformingTo: .data)
    let data: Data
    init(url: URL) throws { data = try Data(contentsOf: url) }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct SettingsView: View {
    let app: AppModel
    @AppStorage(VoiceCatalog.defaultsKey) private var voiceID = VoiceCatalog.englishVoices().first?.identifier ?? ""
    @State private var exportFile: BackupFile?
    @State private var exportName = "Milo backup"
    @State private var showingExport = false
    @State private var importing = false
    @State private var pickedBackup: URL?            // copied into the sandbox, waiting for a passphrase
    @State private var askPassphrase = false
    @State private var restorePassphrase = ""
    @State private var prepared: PreparedRestore?
    @State private var working = false
    @State private var confirmDelete = false
    @State private var message: (title: String, body: String)?

    private var service: BackupService { BackupService(app: app) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        PrivacyView()
                    } label: {
                        Label("Everything Milo knows stays on this iPhone. There's no account, no cloud and no analytics.",
                              systemImage: "lock.shield")
                            .font(.callout)
                    }
                }
                Section("Milo's mind") {
                    NavigationLink {
                        ModelManagerView(models: app.models, chat: app.chat, kokoro: app.kokoro)
                    } label: {
                        LabeledContent("Model", value: app.models.activeName)
                    }
                    NavigationLink {
                        LibraryView(store: app.documents, modelBytes: app.models.installed.map(\.totalBytes).reduce(0, +))
                    } label: {
                        LabeledContent("Library", value: "\(app.documents.documents.count) documents")
                    }
                    NavigationLink {
                        RemindersView(store: app.reminders)
                    } label: {
                        LabeledContent("Reminders", value: "\(app.reminders.upcoming.count) upcoming")
                    }
                    NavigationLink {
                        MemoriesView(memory: app.memory, app: app)
                    } label: {
                        LabeledContent("Memories", value: app.memory.suggestions.isEmpty ? "\(app.memory.active.count)" : "\(app.memory.suggestions.count) to review")
                    }
                }
                Section {
                    Toggle("Read Milo's replies aloud", isOn: Binding(get: { app.voice.speakReplies }, set: { app.voice.speakReplies = $0 }))
                    Picker("Milo's voice", selection: $voiceID) {
                        ForEach(app.kokoro.sortedVoices, id: \.self) { name in
                            Text(KokoroLibrary.label(name)).tag(KokoroLibrary.prefix + name)
                        }
                        ForEach(VoiceCatalog.englishVoices(), id: \.identifier) { v in
                            Text(VoiceCatalog.label(v)).tag(v.identifier)
                        }
                    }
                } header: { Text("Voice") } footer: {
                    Text(app.voice.canListen
                         ? "Tap the waveform in chat for a hands-free conversation, or hold the microphone to say one message. Speech is recognised on this iPhone and never recorded. For a more natural voice, download a Premium or Enhanced English voice in the iPhone's Settings \u{2192} Accessibility \u{2192} Spoken Content \u{2192} Voices."
                         : "Offline speech recognition isn't available here, so the microphone is hidden. Replies can still be read aloud.")
                }
                Section {
                    Button("Export backup…", systemImage: "square.and.arrow.up") { showingExport = true }
                    Button("Restore from backup…", systemImage: "square.and.arrow.down") { importing = true }
                    if working { HStack { ProgressView(); Text("Working…") } }
                } header: { Text("Backup") } footer: {
                    Text("A backup holds Milo's appearance, conversations, memories, reminders, documents and settings (not models). Keep it in Files or on a computer so a deleted app or an expired install can't lose anything. Restoring replaces everything; a copy of the current data is kept first.")
                }
                Section {
                    NavigationLink { PermissionsView() } label: { Label("Permissions", systemImage: "hand.raised") }
                }
                Section {
                    Button("Delete all Milo data…", systemImage: "trash", role: .destructive) { confirmDelete = true }
                }
                #if DEBUG
                Section("Developer") {
                    Button("Add 1,000 test messages") { app.chat.seedTestMessages(1_000) }
                }
                #endif
                Section {
                    LabeledContent("Version", value: BackupService.appVersion)
                    LabeledContent("Data format", value: "\(AppDatabase.schemaVersion)")
                }
            }
            .navigationTitle("Settings")
            .disabled(working)
            .sheet(isPresented: $showingExport) { ExportSheet { passphrase in export(passphrase) } }
            .fileExporter(isPresented: Binding(get: { exportFile != nil }, set: { if !$0 { exportFile = nil } }),
                          document: exportFile, contentType: BackupFile.contentType, defaultFilename: exportName) { result in
                if case .failure(let e) = result { message = ("Export failed", e.localizedDescription) }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: BackupFile.readableContentTypes) { pick($0) }
            .alert("Backup passphrase", isPresented: $askPassphrase) {
                SecureField("Passphrase", text: $restorePassphrase)
                Button("Open") { open(passphrase: restorePassphrase) }
                Button("Cancel", role: .cancel) { discardPick() }
            } message: { Text("This backup is encrypted. Enter the passphrase it was made with.") }
            .confirmationDialog("Replace all of Milo's data?", isPresented: Binding(get: { prepared != nil }, set: { if !$0, let p = prepared { service.discard(p); prepared = nil } }),
                                titleVisibility: .visible, presenting: prepared) { p in
                Button("Replace with this backup", role: .destructive) { restore(p) }
                Button("Cancel", role: .cancel) {}
            } message: { p in
                Text(p.summary.description + "\n\nYour current data will be replaced. A copy of it is saved on this iPhone first.")
            }
            .sheet(isPresented: $confirmDelete) { DeleteAllSheet(app: app) }
            .alert(message?.title ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK") {}
            } message: { Text(message?.body ?? "") }
        }
    }

    // MARK: Export

    private func export(_ passphrase: String?) {
        working = true
        defer { working = false }
        do {
            let url = try service.export(passphrase: passphrase)
            exportName = url.deletingPathExtension().lastPathComponent
            exportFile = try BackupFile(url: url)
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        } catch { message = ("Export failed", error.localizedDescription) }
    }

    // MARK: Restore

    private func pick(_ result: Result<URL, Error>) {
        do {
            let picked = try result.get()
            let scoped = picked.startAccessingSecurityScopedResource()
            defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
            let local = FileManager.default.temporaryDirectory.appending(path: "pick-\(UUID().uuidString)-\(picked.lastPathComponent)")
            try FileManager.default.copyItem(at: picked, to: local)
            pickedBackup = local
            if BackupArchive.isEncrypted(local) {
                restorePassphrase = ""
                askPassphrase = true
            } else {
                open(passphrase: nil)
            }
        } catch {
            message = ("Can't restore", (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// The dry run: unpack and check everything, then show what's inside.
    private func open(passphrase: String?) {
        guard let file = pickedBackup else { return }
        working = true
        defer { working = false; restorePassphrase = "" }
        do {
            prepared = try service.prepare(file, passphrase: passphrase)
            discardPick()
        } catch {
            if case BackupArchive.Failure.wrongPassphrase = error {
                message = ("Wrong passphrase", BackupArchive.Failure.wrongPassphrase.errorDescription ?? "")
                askPassphrase = true   // try again; the picked file is kept
                return
            }
            discardPick()
            message = ("Can't restore", (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func discardPick() {
        if let f = pickedBackup { try? FileManager.default.removeItem(at: f) }
        pickedBackup = nil
    }

    private func restore(_ p: PreparedRestore) {
        working = true
        defer { working = false; prepared = nil }
        do {
            try service.apply(p, safetyDirectory: try? AppDatabase.safetyCopyDirectory)
            message = ("Restored", p.summary.description)
        } catch {
            message = ("Restore failed", (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }
}

private struct ExportSheet: View {
    let export: (String?) -> Void
    @State private var encrypt = true
    @State private var passphrase = ""
    @State private var again = ""
    @Environment(\.dismiss) private var dismiss

    private var ok: Bool { !encrypt || (passphrase.count >= 8 && passphrase == again) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Encrypt with a passphrase", isOn: $encrypt)
                } footer: {
                    Text(encrypt ? "Anyone with the file and the passphrase can read it. If you forget the passphrase, the backup can't be opened by anyone, including you."
                                 : "Without encryption, anyone who gets the file can read your conversations and memories.")
                }
                if encrypt {
                    Section {
                        SecureField("Passphrase (8 characters or more)", text: $passphrase).textContentType(.newPassword)
                        SecureField("Same again", text: $again).textContentType(.newPassword)
                        if !again.isEmpty && passphrase != again { Text("They don't match.").foregroundStyle(.orange).font(.footnote) }
                    }
                }
            }
            .navigationTitle("Export backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Export") {
                        let p = encrypt ? passphrase : nil
                        dismiss()
                        // Let the sheet close before the file exporter opens.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { export(p) }
                    }
                    .disabled(!ok)
                }
            }
        }
    }
}

private struct DeleteAllSheet: View {
    let app: AppModel
    @State private var typed = ""
    @State private var includeModels = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("This erases every conversation, memory, reminder and document, Milo's appearance and your settings. It can't be undone. Export a backup first if you might want any of it.")
                    Toggle("Also delete downloaded models", isOn: $includeModels)
                }
                Section {
                    TextField("Type DELETE to confirm", text: $typed)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    if let error { Text(error).foregroundStyle(.orange) }
                }
            }
            .navigationTitle("Delete all data")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .destructiveAction) {
                    Button("Delete", role: .destructive) {
                        Task {
                            do { try await app.deleteAllData(includingModels: includeModels); dismiss() }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                    .disabled(typed.trimmingCharacters(in: .whitespaces) != "DELETE")
                }
            }
        }
    }
}
