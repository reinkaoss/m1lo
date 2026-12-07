import AIEngine
import Foundation
import Observation
import UIKit

/// Owns the database and the stores built on it, so a restore can refresh everything at once.
@MainActor @Observable
final class AppModel {
    let db: AppDatabase?
    let profile: ProfileStore
    let chat: ChatStore
    let models: ModelController
    let memory: MemoryStore
    let reminders: ReminderStore
    let documents: DocumentStore
    let voice: VoiceController
    /// Hands-free conversation.
    let talk: TalkController
    /// The optional Kokoro voice.
    let kokoro: KokoroLibrary
    let care: CareStore
    let calendar: CalendarAssistant
    let drafts: MessageDrafts
    /// Opening other apps ("open WhatsApp", "directions to…").
    let apps: AppLauncher
    /// Set by the widget, Siri or the Action Button: go straight into talk mode.
    var talkRequested = false
    private let widgetFolder: URL?
    private let defaults: UserDefaults
    /// Where the pre-restore safety copy goes. Tests pass a temporary folder.
    private let safetyDirectory: URL?

    init(db: AppDatabase?, models: ModelController? = nil, defaults: UserDefaults = .standard,
         notifications: any NotificationScheduling = SystemNotificationScheduler(),
         safetyDirectory: URL? = try? AppDatabase.safetyCopyDirectory,
         libraryFolder: URL? = DocumentStore.standardFolder(),
         voice: VoiceController? = nil, talkParts: (any SpeechRecognising, any SentenceSpeaking)? = nil, widgetFolder: URL? = nil, calendarStore: (any CalendarStoring)? = nil,
         openURL: (@MainActor (URL) async -> Bool)? = nil) {
        self.db = db
        self.defaults = defaults
        self.safetyDirectory = safetyDirectory
        self.models = models ?? ModelController(library: nil, defaults: defaults)
        profile = ProfileStore(db: db)
        chat = ChatStore(db: db, provider: self.models.provider)
        memory = MemoryStore(db: db, provider: self.models.provider, defaults: defaults)
        reminders = ReminderStore(db: db, provider: self.models.provider, center: notifications)
        documents = DocumentStore(db: db, folder: libraryFolder)
        self.voice = voice ?? VoiceController(defaults: defaults)
        if let (recogniser, speaker) = talkParts {
            kokoro = KokoroLibrary(home: nil, dropFolder: nil)
            talk = TalkController(chat: chat, recogniser: recogniser, speaker: speaker, session: nil)
        } else {
            kokoro = .live()
            let recogniser = OnDeviceRecogniser()
            recogniser.managesSession = false
            talk = TalkController(chat: chat, recogniser: recogniser,
                                  speaker: RoutingSentenceSpeaker(library: kokoro, voiceID: { defaults.string(forKey: VoiceCatalog.defaultsKey) }),
                                  session: SystemTalkSession())
        }
        care = CareStore(db: db, center: notifications, defaults: defaults, widgetFolder: widgetFolder)
        calendar = CalendarAssistant(calendar: calendarStore ?? SystemCalendar())
        drafts = MessageDrafts()
        let contacts: (any ContactFinding)? = openURL == nil ? SystemContacts() : nil   // tests pass their own opener and no contacts
        apps = AppLauncher(open: openURL ?? AppLauncher.system, contacts: contacts)
        drafts.contacts = contacts
        self.widgetFolder = widgetFolder
        chat.personaName = profile.profile.name
        wireChat()
    }

    static func live() -> AppModel {
        let app = AppModel(db: try? AppDatabase.onDisk(), models: .live(), widgetFolder: WidgetSnapshot.folder)
        app.learnsFromDocuments = true
        app.documents.embedder = SearchModel.bundled()   // search by meaning; also fills in passages added before it existed
        return app
    }

    /// The one app model, shared by the UI and Siri / Shortcuts intents.
    static let shared = AppModel.live()

    /// Connects each feature to the chat. Order matters: the first interceptor that answers wins.
    private func wireChat() {
        let memory = memory, reminders = reminders, documents = documents, voice = voice, talk = talk
        let calendar = calendar, drafts = drafts, db = db, apps = apps
        talk.beforeStart = { [weak chat] in memory.cancelExtraction(); chat?.startFreshIfStale() }
        chat.willStartTurn = { [weak self] in
            self?.profiling?.cancel()
            memory.cancelExtraction()
            voice.stopSpeaking()
        }
        chat.interceptor = { text, chat in
            if let reply = await reminders.intercept(text) { return reply }
            if let reply = await calendar.intercept(text) { return reply }
            if let reply = await apps.intercept(text) { return reply }
            if let reply = drafts.intercept(text) { return reply }
            if let reply = SourceQuestion.answer(text, messages: chat.messages) { return reply }
            if let reply = await memory.interceptInChat(text, recent: Self.recent(chat)) { return reply }
            if let reply = documents.intercept(text) { return reply }
            if let hello = MemoryPrompts.greetingReply(to: text) { return Interception(reply: hello, context: nil) }
            return nil
        }
        chat.promptAddition = { text, chat in
            let m = memory.promptAddition(for: text)
            let d = await documents.promptAddition(for: text)
            let earlier = ConversationRecall.promptText(ConversationRecall.snippets(db: db, question: text, current: chat.conversation?.id))
            var context = m.context
            context.sources = d.context.sources
            let spoken = talk.isOn ? "This is a spoken conversation: reply in one or two short sentences, with no lists or formatting." : ""
            let abilities = PromptBuilder.asksAboutAbilities(text) ? PromptBuilder.abilities : ""
            let parts = [m.system, d.system, earlier, abilities, spoken].filter { !$0.isEmpty }   // no mood lines: Milo answers plainly
            return PromptAddition(system: parts.joined(separator: "\n\n"), context: context, userFacts: m.userFacts)
        }
        chat.afterReply = { [weak chat, weak self] userText, reply in
            guard let self else { return }
            if MessageDrafts.wantsModelDraft(userText) {   // "help me reply to…": offer the reply as a message to send
                chat?.updateCard(drafts.card(for: MessageDraft(to: nil, body: MessageDrafts.cleaned(reply.text))), in: reply.id)
            }
            if voice.speakReplies && !talk.isOn { voice.speak(reply.text) }   // talk mode speaks for itself
            // With the Kokoro voice the model must stay free for speech, so no background suggestions then.
            guard !talk.voiceNeedsTheModelQuiet, let chat else { return }
            memory.learn(from: userText, recent: Self.recent(chat), messageID: reply.id) { [weak self, weak chat] added, removed in
                // Show what was learned under the reply, so nothing is saved out of sight.
                guard let chat, chat.messages.first(where: { $0.id == reply.id })?.context?.card == nil else { return }
                chat.updateCard(Self.learnedCard(added: added, removed: removed), in: reply.id)
                _ = self
            }
            self.learnFromNextDocument()
        }
        documents.onReady = { [weak self] in self?.learnFromNextDocument() }   // learn from a document as soon as it's read
        chat.cardHandler = { card, accept in
            guard accept else { return (.dismissed, "Not set") }
            switch card.kind {
            case .reminder: return await reminders.accept(card)
            case .calendarEvent: return await calendar.accept(card)
            case .messageDraft: return await drafts.accept(card)
            case .memory: return (.done, nil)
            }
        }
    }

    /// The last few turns, for working out what a correction refers to.
    static func recent(_ chat: ChatStore) -> [(fromUser: Bool, text: String)] {
        chat.messages.filter { $0.state == .complete || $0.state == .stopped }.suffix(6).map { ($0.role == .user, $0.text) }
    }

    static func learnedCard(added: [Memory], removed: [Memory]) -> ActionCard {
        ActionCard(kind: .memory, title: removed.isEmpty ? "Remembered" : "Memory updated", detail: added.map(\.text).joined(separator: "\n"),
                   payload: "{}", status: .done, primaryLabel: "OK", note: "Saved. Change it in Settings \u{2192} Memories.")
    }

    // MARK: Learning from documents

    /// Off in tests; on in the real app.
    var learnsFromDocuments = false
    private static let oldProfiledKey = "documentsReadForFacts2"
    private static let oldPersonalKey = "documentsAboutUser"
    private var profiling: Task<Void, Never>?
    /// A CV or a letter is a few pages. Anything longer is a book or a report, not a description of the user.
    static let longestPersonalDocument = 40

    /// Builds before p27 kept "about you" in settings; it now lives with the document (and in backups and exports).
    private func moveDocumentFlagsIntoDatabase() {
        guard let checked = defaults.stringArray(forKey: Self.oldProfiledKey) else { return }
        let mine = Set(defaults.stringArray(forKey: Self.oldPersonalKey) ?? [])
        for id in checked.compactMap(UUID.init) where documents.documents.contains(where: { $0.id == id }) {
            documents.setAboutUser(id, mine.contains(id.uuidString))
        }
        defaults.removeObject(forKey: Self.oldProfiledKey)
        defaults.removeObject(forKey: Self.oldPersonalKey)
    }

    /// Reads one document that hasn't been looked at yet for facts about the user (a CV says where they work).
    /// One at a time, and only while the chat is idle, because it uses the language model.
    func learnFromNextDocument() {
        moveDocumentFlagsIntoDatabase()
        memory.linkDocumentFacts(to: documents.ready.filter { $0.aboutUser == true }.map(\.id))
        guard learnsFromDocuments, profiling == nil, chat.phase == .idle, !talk.voiceNeedsTheModelQuiet, !talk.isOn else { return }
        guard let doc = documents.ready.first(where: { $0.aboutUser == nil }) else { return }
        guard ((try? db?.chunkCount(for: doc.id)) ?? 0) <= Self.longestPersonalDocument else {
            documents.setAboutUser(doc.id, false)
            return learnFromNextDocument()
        }
        let text = ((try? db?.openingPassages(of: doc.id, limit: 3)) ?? []).map(\.text).joined(separator: "\n")
        profiling = Task { [weak self] in
            guard let self else { return }
            let added = await self.memory.learnFromDocument(title: doc.title, text: text, document: doc.id)
            self.profiling = nil
            guard !Task.isCancelled, self.chat.phase == .idle else { return }   // interrupted by a new message: try again later
            self.documents.setAboutUser(doc.id, added != nil)
            if let added, !added.isEmpty {
                self.chat.post("I read \u{201C}\(doc.title)\u{201D} and learned a few things about you.",
                               context: MessageContext(memoryIDs: added.map(\.id), card: Self.learnedCard(added: added, removed: [])))
            }
            self.learnFromNextDocument()
        }
    }

    /// The app is going to the background: stop any reply, because iOS doesn't allow GPU work
    /// in the background and would terminate the app. The model stays loaded for a quick return.
    func didEnterBackground() {
        refreshWidget()
        Task { await care.scheduleNudge() }
        voice.cancelListening()
        voice.stopSpeaking()
        chat.stop()
        memory.cancelExtraction()
    }

    /// Back in front: a conversation left for a while is finished, so start a clean one.
    func didBecomeActive() async {
        if !talk.isOn { chat.startFreshIfStale() }
        await collectShared()
        learnFromNextDocument()
    }

    /// iOS is short of memory: stop and free the model.
    func didReceiveMemoryWarning() {
        chat.stop()
        memory.cancelExtraction()
        models.handleMemoryWarning()
    }

    /// Launch work: repair scheduled notifications so they match the database exactly.
    func didLaunch() async {
        chat.startFreshIfStale()
        await reminders.rescheduleAll()
        await care.scheduleNudge()
        refreshWidget()
    }

    /// Picks up anything shared into Milo from other apps and starts a chat draft about it.
    func collectShared() async {
        let items = ShareInbox.takeAll(in: widgetFolder)
        guard !items.isEmpty else { return }
        var parts: [String] = []
        for (item, image) in items {
            switch item.kind {
            case .text: if let t = item.text { parts.append("About this:\n\"\(t)\"") }
            case .url: if let t = item.text { parts.append("About this link: \(t)") }
            case .image:
                let text = await Task.detached { () -> String? in
                    guard let image, let cg = UIImage(data: image)?.cgImage else { return nil }
                    return try? DocumentText.ocr(cg)
                }.value
                if let text, !text.isEmpty { parts.append("About this screenshot:\n\"\(text.prefix(4_000))\"") }
                else { parts.append("(I shared a picture, but no text could be read from it.)") }
            }
        }
        chat.startNewConversation()
        chat.pendingQuestion = parts.joined(separator: "\n\n")
        chat.pendingIsDraft = true
    }

    // MARK: Editing memories on a computer

    /// Every memory and document, as the JSON file the memory editor opens.
    func exportMemories() throws -> Data {
        try MemoryExchange.make(memories: memory.all, documents: documents.documents).encoded()
    }

    /// Reads a file and works out what importing it would change. Nothing changes yet.
    func planImport(_ url: URL) throws -> MemoryImportPlan {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try MemoryExchange.decode(try Data(contentsOf: url))
        return MemoryImportPlan.make(file, current: memory.all, documents: documents.documents)
    }

    func applyImport(_ plan: MemoryImportPlan) {
        guard memory.apply(plan) else { return }
        for d in plan.documents {
            if let t = d.newTitle { documents.rename(d.id, to: t) }
            if let about = d.aboutUser { documents.setAboutUser(d.id, about) }
        }
    }

    // MARK: Attaching in chat

    /// Documents dropped into the chat go to the library, where Milo reads them and can answer from them.
    func attach(_ urls: [URL]) {
        let before = Set(documents.documents.map(\.id))
        documents.problem = nil
        documents.importFiles(urls)
        let added = documents.documents.filter { !before.contains($0.id) }
        if !added.isEmpty {
            let names = added.map { "\u{201C}\($0.title)\u{201D}" }.joined(separator: ", ")
            chat.post("Added \(names) to your library. I'm reading \(added.count == 1 ? "it" : "them") now; ask me about \(added.count == 1 ? "it" : "them") in a moment.")
        }
        if let problem = documents.problem {
            documents.problem = nil
            chat.post(problem)
        }
    }

    /// A picture from Photos: saved as a file so the library can read the text in it.
    func attach(image data: Data) {
        let name = "Picture \(Date.now.formatted(.dateTime.day().month().hour().minute()))".replacingOccurrences(of: ":", with: ".").replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appending(path: "\(name).jpg")
        guard let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.9), (try? jpeg.write(to: url)) != nil else {
            return chat.post("I couldn't read that picture.")
        }
        defer { try? FileManager.default.removeItem(at: url) }
        attach([url])
    }

    /// Redraws the Home Screen widget's snapshot.
    func refreshWidget() {
        care.updateWidget(name: profile.profile.name, appearance: profile.profile.appearance)
    }

    /// Re-reads everything from the database.
    func reloadAll() {
        profile.reload()
        chat.reload()
        memory.reload()
        reminders.reload()
        documents.reload()
        care.reload()
        Task { await reminders.rescheduleAll() }
        chat.personaName = profile.profile.name
    }

    /// Replaces all data with a backup's, then reloads every screen.
    func restore(from url: URL) throws -> BackupSummary {
        guard let db else { throw BackupError.damaged("the database isn't open") }
        _ = try AppDatabase.inspectBackup(at: url)   // refuse a bad file before touching anything
        chat.startNewConversation()                  // stop any reply before swapping the data underneath it
        memory.cancelExtraction()
        defer { reloadAll() }                        // whatever the outcome, screens match the database
        return try db.restoreBackup(from: url, safetyDirectory: safetyDirectory)
    }
}
