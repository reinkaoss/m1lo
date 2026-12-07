import CharacterEngine
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct ChatView: View {
    let app: AppModel
    @State private var draft = ""
    @State private var showingConversations = false
    @State private var talking = false
    @FocusState private var composerFocused: Bool

    private var chat: ChatStore { app.chat }
    private var profile: ProfileStore { app.profile }

    private var expression: CharacterExpression {
        switch app.voice.state {
        case .listening: .focused
        case .speaking: .talking
        case .idle: chat.expression
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                MiloHeader(appearance: profile.profile.appearance, expression: expression,
                           name: profile.profile.name, phase: chat.phase, voice: app.voice.state)
                Divider()
                MessageList(app: app)
                    .onTapGesture { composerFocused = false }
                if let suggestion = app.memory.suggestions.first, chat.phase == .idle {
                    SuggestionBar(memory: suggestion, store: app.memory)
                }
                Composer(text: $draft, focused: $composerFocused, phase: chat.phase, canSend: chat.canSend,
                         send: { chat.send(draft); draft = "" }, stop: chat.stop,
                         voice: app.voice, attach: { app.attach($0) }, attachImage: { app.attach(image: $0) })
            }
            .background(Color(red: 0.11, green: 0.12, blue: 0.17).ignoresSafeArea())
            .navigationTitle(chat.conversation?.title ?? "New conversation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Conversations", systemImage: "list.bullet") { showingConversations = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Talk", systemImage: "waveform.circle") { talking = true }
                        .disabled(!app.voice.canListen || chat.phase != .idle)
                        .accessibilityHint("Hands-free conversation")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New conversation", systemImage: "square.and.pencil") { chat.startNewConversation() }
                        .disabled(chat.messages.isEmpty)
                }
            }
            .sheet(isPresented: $showingConversations) { ConversationsView(chat: chat) }
            .fullScreenCover(isPresented: $talking) { TalkView(app: app) }
            .task(id: app.talkRequested) {
                // From the widget, Siri or the Action Button.
                guard app.talkRequested else { return }
                app.talkRequested = false
                if app.voice.canListen { chat.stop(); talking = true }
            }
            .task(id: chat.pendingQuestion) {
                // From Siri ("Ask Milo") or the share sheet.
                guard let q = chat.pendingQuestion else { return }
                chat.pendingQuestion = nil
                if chat.pendingIsDraft { draft = q; chat.pendingIsDraft = false; composerFocused = true }
                else if chat.canSend { chat.send(q) } else { draft = q }
            }
            .alert("Something went wrong", isPresented: Binding(get: { chat.problem != nil }, set: { if !$0 { chat.problem = nil } })) {
                Button("OK") {}
            } message: { Text(chat.problem ?? "") }
            .alert("Voice", isPresented: Binding(get: { app.voice.problem != nil }, set: { if !$0 { app.voice.problem = nil } })) {
                Button("OK") {}
            } message: { Text(app.voice.problem ?? "") }
        }
    }
}

// MARK: - Milo

private struct MiloHeader: View {
    let appearance: CharacterAppearance
    let expression: CharacterExpression
    let name: String
    let phase: ChatStore.Phase
    var voice: VoiceController.State = .idle
    @State private var reactionText: String? = "What’s on your mind?"

    var body: some View {
        HStack(spacing: 12) {
            CharacterView(appearance: appearance, expression: expression, fill: 1, onReaction: { reactionText = $0.phrase })
                .frame(width: 88, height: 88)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline).foregroundStyle(.white)
                if let reactionText { CharacterSpeechBubble(reactionText) }
                else { Text(status).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .onChange(of: expression, initial: true) { old, new in
            switch new {
            case .thinking: reactionText = "Let me think…"
            case .focused: reactionText = "I’m listening."
            case .talking: reactionText = nil
            case .sad: reactionText = "Let’s try that again."
            case .idle: if old == .talking { reactionText = "Over to you." }
            default: break
            }
        }
        .task(id: reactionText) {
            guard reactionText != nil else { return }
            do { try await Task.sleep(for: .seconds(5)); reactionText = nil } catch {}
        }
    }

    private var status: String {
        if voice == .listening { return "Listening…" }
        if voice == .speaking { return "Speaking…" }
        switch phase {
        case .idle: return "Here for you · on this phone only"
        case .waiting: return "Thinking…"
        case .streaming: return "Replying…"
        }
    }
}

// MARK: - Messages

private struct MessageList: View {
    let app: AppModel
    private var chat: ChatStore { app.chat }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if chat.messages.isEmpty {
                    EmptyChat(brainName: app.models.activeName)
                }
                ForEach(chat.messages) { m in
                    MessageRow(message: m, isLast: m.id == chat.messages.last?.id, canRetry: chat.canRetry, retry: chat.retry,
                               memories: { app.memory.memories(ids: $0) },
                               respond: { card, accept in chat.respond(to: card, in: m.id, accept: accept) },
                               speak: { app.voice.speak(m.text) })
                        .id(m.id)
                }
            }
            .padding()
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
    }
}

private struct EmptyChat: View {
    let brainName: String
    var body: some View {
        VStack(spacing: 8) {
            Text("Say hello to Milo").font(.headline)
            Text(brainName == "Practice brain"
                 ? "Milo is using the practice brain. Import a model in Settings for real replies. Typing \u{201C}long\u{201D} gives a long reply, and \u{201C}fail\u{201D} tests retry."
                 : "Thinking with \(brainName), entirely on this iPhone.")
                .font(.footnote)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary)
        .padding(.top, 40)
        .padding(.horizontal)
    }
}

private struct MessageRow: View {
    let message: ChatMessage
    let isLast: Bool
    let canRetry: Bool
    let retry: () -> Void
    let memories: ([UUID]) -> [Memory]
    let respond: (ActionCard, Bool) -> Void
    var speak: () -> Void = {}
    @State private var showingMemories = false
    @State private var shownSource: SourceRef?

    private var isUser: Bool { message.role == .user }

    var body: some View {
        HStack {
            if isUser { Spacer(minLength: 48) }
            VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
                bubble
                if let card = message.context?.card { ActionCardView(card: card, respond: respond) }
                if let ctx = message.context, !isUser, !ctx.sources.isEmpty || !ctx.memoryIDs.isEmpty { contextFooter(ctx) }
                footer
            }
            if !isUser { Spacer(minLength: 48) }
        }
    }

    @ViewBuilder private var bubble: some View {
        Group {
            if message.text.isEmpty && message.state == .streaming {
                TypingDots()
            } else {
                if isUser { Text(message.text).textSelection(.enabled) } else { MarkdownText(text: message.text) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .foregroundStyle(.white)
        .background(isUser ? Color.accentColor : Color.white.opacity(0.1), in: .rect(cornerRadius: 18))
        .contextMenu {
            if !message.text.isEmpty {
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
            }
            if !isUser && !message.text.isEmpty {
                Button("Read aloud", systemImage: "speaker.wave.2", action: speak)
            }
            if isLast && !isUser && canRetry {
                Button("Retry", systemImage: "arrow.clockwise", action: retry)
            }
        }
        .accessibilityLabel("\(isUser ? "You" : "Milo"): \(message.text)")
    }

    private func contextFooter(_ ctx: MessageContext) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(ctx.sources) { src in
                Button { shownSource = src } label: {
                    Label("[\(src.number)] \(src.label)", systemImage: "doc.text").lineLimit(1)
                }
            }
            if !ctx.memoryIDs.isEmpty {
                Button { showingMemories = true } label: {
                    Label("Used \(ctx.memoryIDs.count) \(ctx.memoryIDs.count == 1 ? "memory" : "memories")", systemImage: "brain")
                }
            }
        }
        .font(.caption)
        .buttonStyle(.borderless)
        .padding(.horizontal, 4)
        .sheet(isPresented: $showingMemories) { UsedMemoriesSheet(ids: ctx.memoryIDs, memories: memories) }
        .sheet(item: $shownSource) { src in SourceSheet(source: src) }
    }

    @ViewBuilder private var footer: some View {
        let note: String? = switch message.state {
        case .stopped: "Stopped"
        case .interrupted: "Interrupted when the app closed"
        case .failed: message.errorText ?? "Couldn't reply"
        case .complete, .streaming: nil
        }
        if note != nil || (isLast && !isUser && canRetry && message.state != .complete) {
            HStack(spacing: 10) {
                if let note {
                    Label(note, systemImage: message.state == .failed ? "exclamationmark.triangle" : "stop.circle")
                        .font(.caption)
                        .foregroundStyle(message.state == .failed ? .orange : .secondary)
                }
                if isLast && !isUser && canRetry {
                    Button("Retry", systemImage: "arrow.clockwise", action: retry)
                        .font(.caption.bold())
                        .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 4)
        }
    }
}

private struct TypingDots: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.35)) { ctx in
            let step = Int(ctx.date.timeIntervalSinceReferenceDate / 0.35) % 3
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    Circle().frame(width: 7, height: 7).opacity(i == step ? 1 : 0.35)
                }
            }
            .frame(height: 20)
        }
        .accessibilityLabel("Milo is thinking")
    }
}

// MARK: - Context

private struct UsedMemoriesSheet: View {
    let ids: [UUID]
    let memories: ([UUID]) -> [Memory]
    var body: some View {
        let found = memories(ids)
        NavigationStack {
            List {
                Section {
                    ForEach(found) { Text($0.text) }
                    if found.count < ids.count {
                        Text("\(ids.count - found.count) you've since deleted").foregroundStyle(.secondary)
                    }
                } footer: { Text("Milo had these in mind for this reply. Manage them in Settings \u{2192} Memories.") }
            }
            .navigationTitle("Memories used")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
    }
}

private struct SourceSheet: View {
    let source: SourceRef
    var body: some View {
        NavigationStack {
            ScrollView { Text(source.excerpt).textSelection(.enabled).padding() }
                .navigationTitle(source.label)
                .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }
}

/// A proposed action under a reply. Nothing happens until the primary button is tapped.
struct ActionCardView: View {
    let card: ActionCard
    let respond: (ActionCard, Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(card.title, systemImage: icon).font(.subheadline.bold())
            Text(card.detail).font(.callout)
            switch card.status {
            case .pending:
                HStack {
                    Button(card.primaryLabel) { respond(card, true) }.buttonStyle(.borderedProminent)
                    Button("Not now", role: .cancel) { respond(card, false) }.buttonStyle(.bordered)
                }
            case .done: Label(card.note ?? "Done", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
            case .dismissed: Label(card.note ?? "Dismissed", systemImage: "xmark.circle").foregroundStyle(.secondary).font(.caption)
            case .failed: Label(card.note ?? "Couldn't do that", systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
            }
        }
        .padding(12)
        .frame(maxWidth: 320, alignment: .leading)
        .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.accentColor.opacity(0.5)))
        .accessibilityElement(children: .contain)
    }

    private var icon: String {
        switch card.kind {
        case .reminder: "bell"
        case .calendarEvent: "calendar.badge.plus"
        case .messageDraft: "square.and.pencil"
        case .memory: "brain"
        }
    }
}

private struct SuggestionBar: View {
    let memory: Memory
    let store: MemoryStore
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "brain").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Remember this?").font(.caption).foregroundStyle(.secondary)
                Text(memory.text).font(.footnote).lineLimit(2)
            }
            Spacer()
            Button("Keep") { store.approve(memory) }.buttonStyle(.borderedProminent).controlSize(.small)
            Button("No", role: .destructive) { store.dismiss(memory) }.buttonStyle(.bordered).controlSize(.small)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Composer

private struct Composer: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let phase: ChatStore.Phase
    let canSend: Bool
    let send: () -> Void
    let stop: () -> Void
    var voice: VoiceController? = nil
    var attach: ([URL]) -> Void = { _ in }
    var attachImage: (Data) -> Void = { _ in }
    @State private var holding = false
    @State private var pickingFiles = false
    @State private var pickingPhotos = false
    @State private var photos: [PhotosPickerItem] = []

    /// What Milo can read: PDFs, books, text, Markdown and pictures (read as text).
    static let attachable: [UTType] = [.pdf, .epub, .plainText, .image] + ["md", "markdown"].compactMap { UTType(filenameExtension: $0) }

    private var busy: Bool { phase != .idle }
    private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Menu {
                Button("Files", systemImage: "folder") { pickingFiles = true }
                Button("Photos", systemImage: "photo.on.rectangle") { pickingPhotos = true }
            } label: {
                Image(systemName: "paperclip").font(.system(size: 20, weight: .medium)).frame(width: 34, height: 40)
            }
            .disabled(busy)
            .accessibilityLabel("Add a document or picture")
            TextField(voice?.state == .listening ? "Listening…" : "Message Milo",
                      text: voice?.state == .listening ? .constant(voice?.transcript ?? "") : $text, axis: .vertical)
                .lineLimit(1...6)
                .focused(focused)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.white.opacity(0.08), in: .rect(cornerRadius: 20))
                .onSubmit { if !busy && !empty { send() } }
            if busy {
                Button(action: stop) {
                    Image(systemName: "stop.circle.fill").font(.system(size: 34))
                }
                .accessibilityLabel("Stop reply")
            } else if empty, let voice, voice.canListen || voice.state == .listening {
                micButton(voice)
            } else {
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 34))
                }
                .disabled(empty || !canSend)
                .accessibilityLabel("Send")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: Self.attachable, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { attach(urls) }
        }
        .photosPicker(isPresented: $pickingPhotos, selection: $photos, maxSelectionCount: 5, matching: .images)
        .onChange(of: photos) { _, picked in
            guard !picked.isEmpty else { return }
            photos = []
            Task {
                for item in picked {
                    if let data = try? await item.loadTransferable(type: Data.self) { attachImage(data) }
                }
            }
        }
    }

    /// Hold to talk; release to send. With VoiceOver, double-tap starts and double-tap again sends.
    private func micButton(_ voice: VoiceController) -> some View {
        let listening = voice.state == .listening
        return Image(systemName: listening ? "waveform.circle.fill" : "mic.circle.fill")
            .font(.system(size: 34))
            .foregroundStyle(listening ? Color.red : Color.accentColor)
            .symbolEffect(.pulse, isActive: listening)
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: 0, maximumDistance: 80) {} onPressingChanged: { pressing in
                if pressing, !holding {
                    holding = true
                    Task { await voice.beginListening { spoken in text = spoken; send() } }
                } else if !pressing, holding {
                    holding = false
                    voice.endListening()
                }
            }
            .accessibilityElement()
            .accessibilityLabel(listening ? "Stop listening and send" : "Talk to Milo")
            .accessibilityHint("Hold to talk, release to send")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                if listening { voice.endListening() }
                else { Task { await voice.beginListening { spoken in text = spoken; send() } } }
            }
            .disabled(!canSend)
    }
}

// MARK: - Conversations

private struct ConversationsView: View {
    let chat: ChatStore
    @State private var items: [Conversation] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(items) { c in
                    Button {
                        do { try chat.open(c.id) } catch { chat.problem = error.localizedDescription }
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.title).foregroundStyle(.primary)
                            Text("\(c.messageCount) messages · \(c.updatedAt.formatted(date: .numeric, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .listRowBackground(c.id == chat.conversation?.id ? Color.accentColor.opacity(0.2) : nil)
                }
                .onDelete { offsets in
                    for i in offsets { chat.deleteConversation(items[i].id) }
                    items = chat.allConversations()
                }
            }
            .overlay { if items.isEmpty { ContentUnavailableView("No conversations yet", systemImage: "bubble.left") } }
            .navigationTitle("Conversations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { items = chat.allConversations() }
        }
    }
}
