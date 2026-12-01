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
        #expect(speaker.spoken.last?.contains("Say yes or no") == true)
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
