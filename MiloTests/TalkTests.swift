import Foundation
import Testing
@testable import Milo

@MainActor
final class FakeSentenceSpeaker: SentenceSpeaking {
    var spoken: [String] = []
    var stops = 0
    var waitsForWholeReply = false
    var prepared = 0, released = 0
    func prepare() async { prepared += 1 }
    func shutDown() { released += 1 }
    private var waiting: [@MainActor () -> Void] = []
    private var pending = 0
    func enqueue(_ sentence: String) { spoken.append(sentence); pending += 1 }
    func whenDrained(_ done: @escaping @MainActor () -> Void) { if pending == 0 { done() } else { waiting.append(done) } }
    func stopAll() { stops += 1; pending = 0; waiting = [] }
    /// Finishes speaking everything queued.
    func drain() { pending = 0; let w = waiting; waiting = []; for c in w { c() } }
}

@MainActor
struct TalkTests {
    let rec = FakeRecogniser()
    let speaker = FakeSentenceSpeaker()
    let provider = ScriptedProvider()
    let app: AppModel

    init() throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        app = AppModel(db: try AppDatabase.inMemory(), models: ModelController(library: nil, practice: provider, defaults: defaults),
                       defaults: defaults, notifications: FakeNotifications(), safetyDirectory: nil,
                       talkParts: (rec, speaker), calendarStore: FakeCalendar())
        app.talk.pause = .milliseconds(60)
        app.talk.pollEvery = .milliseconds(10)
    }

    private func settle(_ ms: Int = 150) async throws { try await Task.sleep(for: .milliseconds(ms)) }

    @Test func aPauseEndsYourTurnAndTheReplyIsSpokenSentenceBySentence() async throws {
        let talk = app.talk
        await talk.start()
        #expect(talk.state == .listening && rec.started == 1)
        rec.hear("What's the")
        rec.hear("What's the weather like")
        try await settle()
        #expect(rec.stopped == 1)                           // the pause ended the turn
        rec.finish("What's the weather like?")
        #expect(talk.state == .thinking)
        #expect(app.chat.messages.first?.text == "What's the weather like?")   // saved in the chat too

        try await settle(60)
        provider.token("I can't check the weather. ")
        provider.token("But I hope it's **sunny** [1]")
        try await settle()
        #expect(speaker.spoken == ["I can't check the weather."])   // spoken before the reply has finished
        #expect(talk.state == .speaking)
        provider.finish()
        await app.chat.waitUntilIdle()
        try await settle()
        #expect(speaker.spoken == ["I can't check the weather.", "But I hope it's sunny"])   // markdown and [1] dropped
        speaker.drain()
        #expect(talk.state == .listening && rec.started == 2)   // then listens again, never while speaking
    }

    @Test func tappingInterruptsMiloAndListens() async throws {
        let talk = app.talk
        await talk.start()
        rec.hear("Tell me a long story"); rec.finish("Tell me a long story")
        try await settle(60)
        provider.token("Once upon a time. There was a ")
        try await settle()
        #expect(talk.state == .speaking)
        talk.tap()
        #expect(talk.state == .listening && speaker.stops == 1)
        await app.chat.waitUntilIdle()
        #expect(app.chat.phase == .idle)
    }

    @Test func cardsCanBeAnsweredOutLoud() async throws {
        let talk = app.talk
        await talk.start()
        rec.hear("remind me to stretch in 10 minutes"); rec.finish("Remind me to stretch in 10 minutes")
        try await settle()
        #expect(speaker.spoken.count == 1 && speaker.spoken.last?.hasPrefix("Stretch, today at") == true && speaker.spoken.last?.hasSuffix("Set it?") == true)
        #expect(talk.awaitingAnswer)
        speaker.drain()
        rec.hear("yes please"); rec.finish("Yes please")
        try await settle()
        #expect(app.reminders.upcoming.map(\.title) == ["Stretch"])
        #expect(speaker.spoken.last == "Done.")
        #expect(app.chat.messages.last?.context?.card?.status == .done)
    }

    @Test func silenceEndsTalkModeAndStopTurnsEverythingOff() async throws {
        let talk = app.talk
        talk.giveUpAfter = .milliseconds(80)
        await talk.start()
        try await settle()
        #expect(talk.state == .off && rec.cancelled == 1)    // microphone off when nobody's talking
        await talk.start()
        talk.stop()
        #expect(talk.state == .off)
    }

    @Test func readAloudStaysQuietDuringTalkMode() async throws {
        app.voice.speakReplies = true
        await app.talk.start()
        rec.hear("hi"); rec.finish("Hi")
        try await settle(60)
        provider.token("Hello!"); provider.finish()
        await app.chat.waitUntilIdle()
        #expect(app.voice.state != .speaking)
    }

    /// A voice that runs on MLX (Kokoro) must not speak while the language model is still writing.
    @Test func anMLXVoiceWaitsForTheWholeReplyAndKeepsTheModelFree() async throws {
        speaker.waitsForWholeReply = true
        let talk = app.talk
        await talk.start()
        #expect(speaker.prepared == 1)
        rec.hear("My name is Sam and I live in Leeds"); rec.finish("My name is Sam and I live in Leeds")
        try await settle(60)
        provider.token("Nice to meet you. ")
        provider.token("Leeds is lovely.")
        try await settle()
        #expect(speaker.spoken.isEmpty && talk.state == .thinking)   // nothing spoken while the model is busy
        provider.finish()
        await app.chat.waitUntilIdle()
        try await settle()
        #expect(speaker.spoken == ["Nice to meet you.", "Leeds is lovely."])
        #expect(provider.prompts.count == 1)                         // no background memory extraction either
        talk.stop()
        #expect(speaker.released == 1)
    }

    @Test func sentencesAreSplitForSpeaking() {
        let (a, n) = SpokenText.sentences(in: "Hi there! How are you? I'm", from: 0, final: false)
        #expect(a == ["Hi there!", "How are you?"])
        let (b, m) = SpokenText.sentences(in: "Hi there! How are you? I'm fine.", from: n, final: true)
        #expect(b == ["I'm fine."] && m == "Hi there! How are you? I'm fine.".count)
        #expect(SpokenText.sentences(in: "Pi is 3.14 roughly", from: 0, final: false).0.isEmpty)   // no break inside numbers
        #expect(SpokenText.clean("- **Bold** see [docs](https://x.y) [2]") == "Bold see docs")
        #expect(TalkController.yesOrNo("Yeah go on") == true && TalkController.yesOrNo("No thanks") == false)
        #expect(TalkController.yesOrNo("What time is it?") == nil)
    }
}

@MainActor
struct KokoroLibraryTests {
    private func folders() throws -> (home: URL, drop: URL) {
        let base = FileManager.default.temporaryDirectory.appending(path: "milo-kokoro-\(UUID().uuidString)")
        let drop = base.appending(path: "Documents/Models")
        try FileManager.default.createDirectory(at: drop, withIntermediateDirectories: true)
        return (base.appending(path: "Library/Voices/Kokoro"), drop)
    }

    private func putVoice(in drop: URL, model: Data) throws -> URL {
        let dir = drop.appending(path: "Kokoro-82M")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try model.write(to: dir.appending(path: "kokoro-v1_0.safetensors"))
        try Data([1, 2, 3]).write(to: dir.appending(path: "voices.safetensors"))
        return dir
    }

    @Test func theGenuineModelIsFoundCheckedAndMovedIn() async throws {
        let (home, drop) = try folders()
        let model = Data(repeating: 9, count: 4096)
        let dir = try putVoice(in: drop, model: model)
        let hash = try #require(KokoroLibrary.sha256(of: dir.appending(path: "kokoro-v1_0.safetensors")))
        let lib = KokoroLibrary(home: home, dropFolder: drop, expectedBytes: 4096, expectedSHA256: hash)
        #expect(lib.waiting?.lastPathComponent == "Kokoro-82M" && !lib.isInstalled)
        await lib.install()
        #expect(lib.isInstalled && lib.waiting == nil && lib.problem == nil)
        #expect(!FileManager.default.fileExists(atPath: dir.path))          // moved, not copied
        #expect(try home.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        lib.delete()
        #expect(!lib.isInstalled)
    }

    @Test func aDifferentFileWithTheSameNameIsRefused() async throws {
        let (home, drop) = try folders()
        let dir = try putVoice(in: drop, model: Data(repeating: 1, count: 4096))
        let lib = KokoroLibrary(home: home, dropFolder: drop, expectedBytes: 4096, expectedSHA256: String(repeating: "0", count: 64))
        await lib.install()
        #expect(!lib.isInstalled && lib.problem?.contains("isn't the Kokoro model") == true)
        #expect(FileManager.default.fileExists(atPath: dir.path))           // left where it was
    }

    @Test func voiceNamesReadNicely() {
        #expect(KokoroLibrary.label("bf_emma") == "Emma (Kokoro), British English")
        #expect(KokoroLibrary.label("am_adam") == "Adam (Kokoro), American English")
    }
}

// MARK: - Phase 16: a clean history, short spoken cards

@MainActor
struct CleanHistoryTests {
    private func message(_ role: ChatMessage.Role, _ text: String, minutesAgo: Double = 0) -> ChatMessage {
        ChatMessage(id: UUID(), conversationID: UUID(), seq: 0, role: role, text: text, state: .complete, errorText: nil,
                    createdAt: Date.now.addingTimeInterval(-minutesAgo * 60), context: nil)
    }

    @Test func linesMiloKeepsRepeatingAreHiddenFromTheModel() {
        let tic = "I feel happy and well looked after."
        let history = ChatStore.promptHistory([
            message(.user, "Hey"), message(.assistant, "Ah, yes! I'm Milo. I'm your little pixel-art friend. \(tic)"),
            message(.user, "What's my name?"), message(.assistant, "Ah, yes! I'm Milo. I'm your little pixel-art friend. \(tic)"),
            message(.user, "Tell me a joke"), message(.assistant, "Why don't scientists trust atoms? Because they make up everything! \(tic)"),
            message(.user, "What's my name?"),
        ])
        let seen = history.map(\.text).joined(separator: "\n")
        #expect(!seen.contains("well looked after"))
        #expect(!seen.contains("pixel-art"))
        #expect(seen.contains("scientists trust atoms"))
        #expect(history.last?.text == "What's my name?")
        // Turns still alternate, starting with the user.
        #expect(history.map(\.role) == [.user, .assistant, .user])
    }

    @Test func onlyTheRecentMessagesAreShown() {
        let many = (0..<40).flatMap { [message(.user, "Question number \($0)?"), message(.assistant, "Answer number \($0) is different.")] }
        #expect(ChatStore.promptHistory(many).count == ChatStore.historyLimit)
    }

    @Test func aCardNoteTheModelCopiedIsRemoved() {
        #expect(ChatStore.tidied("I'll add that!\n\n[Calendar event \u{201C}Book a meeting\u{201D}, Fri 1 Dec, 13:00 for 1 hour: confirmed by the user and saved.]\n\nAnything else?")
                == "I'll add that!\n\nAnything else?")
        #expect(ChatStore.tidied("See [1] for details.") == "See [1] for details.")
    }

    @Test func cardsAreSpokenAsOneShortQuestion() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/London")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 10))!
        let friday = cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 13))!
        let card = ActionCard(kind: .calendarEvent, title: "Meeting", detail: "Fri 4 Dec, 13:00 for 1 hour \u{00B7} Work (iCloud)",
                              payload: ActionCard.payload(EventDraft(title: "Meeting", start: friday)), primaryLabel: "Add to calendar")
        #expect(SpokenText.question(for: card, now: now, calendar: cal) == "Meeting, Friday at 1 pm. Add it?")
        #expect(SpokenText.when(cal.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 9, minute: 30))!, now: now, calendar: cal) == "tomorrow at 9:30 am")
        #expect(SpokenText.when(cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 0))!, now: now, calendar: cal) == "Friday 18 December at 12 am")
    }
}

@MainActor
struct SourceQuestionTests {
    func msg(_ role: ChatMessage.Role, _ text: String, _ ctx: MessageContext? = nil) -> ChatMessage {
        ChatMessage(id: UUID(), conversationID: UUID(), seq: 0, role: role, text: text, state: .complete, createdAt: .now, context: ctx)
    }

    @Test func whereAnAnswerCameFrom() {
        for q in ["Where did you get that information from?", "So you didn\u{2019}t read that in the lord of the rings book?", "How do you know that?", "source?"] {
            #expect(SourceQuestion.asks(q), "\(q)")
        }
        for q in ["Where did you grow up?", "How tall is a hobbit", "Where do I live"] { #expect(!SourceQuestion.asks(q), "\(q)") }
        let general = [msg(.user, "How tall is a hobbit"), msg(.assistant, "A hobbit is typically 10 feet tall.", MessageContext(memoryIDs: [UUID()]))]
        #expect(SourceQuestion.answer("Where did you get that information from?", messages: general)?.reply.contains("general knowledge") == true)
        let src = SourceRef(number: 1, documentID: UUID(), title: "Tolkien", page: 25, excerpt: "between two and four feet")
        let fromBook = [msg(.user, "How tall is a hobbit"), msg(.assistant, "Two to four feet.", MessageContext(sources: [src]))]
        #expect(SourceQuestion.answer("Where did you get that?", messages: fromBook)?.reply.contains("\u{201C}Tolkien\u{201D}, page 25") == true)
        let personal = [msg(.user, "Where do I live?"), msg(.assistant, "London.", MessageContext(memoryIDs: [UUID()]))]
        #expect(SourceQuestion.answer("How do you know that?", messages: personal)?.reply.contains("remember about you") == true)
    }
}

@MainActor
struct HistoryLayoutTests {
    @Test func aMatrixKeepsItsRowsInTheHistory() {
        let c = UUID()
        func m(_ r: ChatMessage.Role, _ t: String) -> ChatMessage { ChatMessage(id: UUID(), conversationID: c, seq: 0, role: r, text: t, state: .complete, createdAt: .now) }
        let matrix = "| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n| 7 | 8 | 9 |"
        let h = ChatStore.promptHistory([m(.user, "Write a maths matrix"), m(.assistant, matrix), m(.user, "Not bad")])
        #expect(h.map(\.text) == ["Write a maths matrix", matrix, "Not bad"])
    }
}
