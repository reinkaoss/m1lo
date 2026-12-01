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
    private let widgetFolder: URL?
    /// Where the pre-restore safety copy goes. Tests pass a temporary folder.
    private let safetyDirectory: URL?

    init(db: AppDatabase?, models: ModelController? = nil, defaults: UserDefaults = .standard,
         notifications: any NotificationScheduling = SystemNotificationScheduler(),
         safetyDirectory: URL? = try? AppDatabase.safetyCopyDirectory,
         libraryFolder: URL? = DocumentStore.standardFolder(),
         voice: VoiceController? = nil, talkParts: (any SpeechRecognising, any SentenceSpeaking)? = nil, widgetFolder: URL? = nil, calendarStore: (any CalendarStoring)? = nil) {
        self.db = db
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
        self.widgetFolder = widgetFolder
        chat.personaName = profile.profile.name
        wireChat()
    }

    static func live() -> AppModel {
        let app = AppModel(db: try? AppDatabase.onDisk(), models: .live(), widgetFolder: WidgetSnapshot.folder)
        app.documents.embedder = SearchModel.bundled()   // search by meaning; also fills in passages added before it existed
        return app
    }

    /// The one app model, shared by the UI and Siri / Shortcuts intents.
    static let shared = AppModel.live()

    /// Connects each feature to the chat. Order matters: the first interceptor that answers wins.
    private func wireChat() {
        let memory = memory, reminders = reminders, documents = documents, voice = voice, talk = talk
        let calendar = calendar, drafts = drafts, db = db
        talk.beforeStart = { memory.cancelExtraction() }
        chat.willStartTurn = {
            memory.cancelExtraction()
            voice.stopSpeaking()
        }
        chat.interceptor = { text, chat in
            if let reply = await reminders.intercept(text) { return reply }
            if let reply = await calendar.intercept(text) { return reply }
            if let reply = drafts.intercept(text) { return reply }
            if let reply = memory.intercept(text) { return reply }
            if let reply = documents.intercept(text) { return reply }
            return nil
        }
        chat.promptAddition = { text, chat in
            let m = memory.promptAddition(for: text)
            let d = await documents.promptAddition(for: text)
            let earlier = ConversationRecall.promptText(ConversationRecall.snippets(db: db, question: text, current: chat.conversation?.id))
            var context = m.context
            context.sources = d.context.sources
            let parts = [m.system, d.system, earlier].filter { !$0.isEmpty }   // no mood lines: Milo answers plainly
            return PromptAddition(system: parts.joined(separator: "\n\n"), context: context)
        }
        chat.afterReply = { [weak chat] userText, reply in
            if MessageDrafts.wantsModelDraft(userText) {   // "help me reply to…": offer the reply as a message to send
                chat?.updateCard(drafts.card(for: MessageDraft(to: nil, body: MessageDrafts.cleaned(reply.text))), in: reply.id)
            }
            if voice.speakReplies && !talk.isOn { voice.speak(reply.text) }   // talk mode speaks for itself
            // With the Kokoro voice the model must stay free for speech, so no background suggestions then.
            if !talk.voiceNeedsTheModelQuiet { memory.suggest(from: userText, messageID: reply.id) }
        }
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

    /// iOS is short of memory: stop and free the model.
    func didReceiveMemoryWarning() {
        chat.stop()
        memory.cancelExtraction()
        models.handleMemoryWarning()
    }

    /// Launch work: repair scheduled notifications so they match the database exactly.
    func didLaunch() async {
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
