import AVFoundation
import Speech
import Foundation
import Testing
@testable import Milo

@MainActor
final class FakeRecogniser: SpeechRecognising {
    var isAvailableOffline = true
    var permitted = true
    var started = 0, stopped = 0, cancelled = 0
    private var partial: (@MainActor (String) -> Void)?
    private var done: (@MainActor (Result<String, Error>) -> Void)?

    nonisolated func requestPermission() async -> Bool { await MainActor.run { permitted } }
    func start(partial: @escaping @MainActor (String) -> Void, done: @escaping @MainActor (Result<String, Error>) -> Void) throws {
        started += 1; self.partial = partial; self.done = done
    }
    func stop() { stopped += 1 }
    func cancel() { cancelled += 1 }

    func hear(_ text: String) { partial?(text) }
    func finish(_ text: String) { done?(.success(text)) }
    func fail() { done?(.failure(VoiceError.microphoneBusy)) }
}

@MainActor
final class FakeSpeaker: SpeechSpeaking {
    var spoken: [String] = []
    var isSpeaking = false
    private var finished: (@MainActor () -> Void)?
    func speak(_ text: String, finished: @escaping @MainActor () -> Void) { spoken.append(text); isSpeaking = true; self.finished = finished }
    func stopSpeaking() { isSpeaking = false; finished?(); finished = nil }
    func end() { isSpeaking = false; finished?(); finished = nil }
}

@MainActor
struct VoiceTests {
    let rec = FakeRecogniser()
    let speaker = FakeSpeaker()
    let voice: VoiceController
    init() { voice = VoiceController(recogniser: rec, speaker: speaker, defaults: UserDefaults(suiteName: UUID().uuidString)!) }

    @Test func pushToTalkSendsWhatWasHeard() async {
        var sent: [String] = []
        await voice.beginListening { sent.append($0) }
        #expect(voice.state == .listening)
        rec.hear("Remind me to")
        #expect(voice.transcript == "Remind me to")
        voice.endListening()
        #expect(rec.stopped == 1)
        rec.finish("Remind me to call Mum at six.")
        #expect(sent == ["Remind me to call Mum at six."])
        #expect(voice.state == .idle && voice.transcript.isEmpty)
    }

    @Test func cancellingSendsNothing() async {
        var sent: [String] = []
        await voice.beginListening { sent.append($0) }
        rec.hear("Never mind")
        voice.cancelListening()
        rec.finish("Never mind")
        #expect(sent.isEmpty && rec.cancelled == 1 && voice.state == .idle)
    }

    @Test func anErrorKeepsThePartialTranscript() async {
        var sent: [String] = []
        await voice.beginListening { sent.append($0) }
        rec.hear("What's on tomorrow")
        rec.fail()
        #expect(sent == ["What's on tomorrow"])
    }

    @Test func refusesWithoutOfflineRecognitionOrPermission() async {
        rec.isAvailableOffline = false
        await voice.beginListening { _ in }
        #expect(voice.state == .idle && voice.problem == VoiceError.notOffline.errorDescription && rec.started == 0)
        rec.isAvailableOffline = true; rec.permitted = false; voice.problem = nil
        await voice.beginListening { _ in }
        #expect(voice.problem == VoiceError.permissionDenied.errorDescription && rec.started == 0)
    }

    @Test func speakingStopsForListeningAndInterruptions() async {
        voice.speak("Hello there [1], I found it [2].")
        #expect(speaker.spoken == ["Hello there, I found it."])
        #expect(voice.state == .speaking)
        await voice.beginListening { _ in }       // pressing talk stops Milo talking
        #expect(voice.state == .listening && !speaker.isSpeaking)
        voice.handleInterruption()                // a phone call
        #expect(voice.state == .idle && rec.cancelled == 1)
        voice.speak("Back again")
        speaker.end()
        #expect(voice.state == .idle)
    }

    @Test func speakRepliesIsRemembered() {
        let d = UserDefaults(suiteName: UUID().uuidString)!
        VoiceController(recogniser: rec, speaker: speaker, defaults: d).speakReplies = true
        #expect(VoiceController(recogniser: rec, speaker: speaker, defaults: d).speakReplies)
    }
}

@MainActor
struct VoiceChatTests {
    @Test func repliesAreReadAloudWhenTurnedOn() async throws {
        let provider = ScriptedProvider()
        let speaker = FakeSpeaker()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let voice = VoiceController(recogniser: FakeRecogniser(), speaker: speaker, defaults: defaults)
        let app = AppModel(db: try AppDatabase.inMemory(), models: ModelController(library: nil, practice: provider, defaults: defaults),
                           defaults: defaults, notifications: FakeNotifications(), safetyDirectory: nil, voice: voice)
        voice.speakReplies = true
        app.chat.send("Tell me a joke")
        try await Task.sleep(for: .milliseconds(50))
        provider.token("Why did the pixel cross the road [1]?"); provider.finish()
        await app.chat.waitUntilIdle()
        #expect(speaker.spoken == ["Why did the pixel cross the road?"])

        // Sending again stops Milo mid-sentence.
        app.chat.send("Another")
        #expect(!speaker.isSpeaking)
        provider.finish(); await app.chat.waitUntilIdle()
    }

    @Test func goingToTheBackgroundStopsListeningAndSpeaking() async throws {
        let rec = FakeRecogniser(), speaker = FakeSpeaker()
        let voice = VoiceController(recogniser: rec, speaker: speaker, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let app = AppModel(db: try AppDatabase.inMemory(), notifications: FakeNotifications(), safetyDirectory: nil, voice: voice)
        await voice.beginListening { _ in }
        app.didEnterBackground()
        #expect(voice.state == .idle && rec.cancelled == 1)
    }
}

/// The system calls these on background threads. If they were main-actor closures, Swift would stop the app.
struct VoiceThreadingTests {
    @Test func callbacksAreSafeOnBackgroundThreads() async throws {
        let request = SFSpeechAudioBufferRecognitionRequest()
        let tap = OnDeviceRecogniser.tapBlock(feeding: request)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160))
        buffer.frameLength = 160
        let handler = OnDeviceRecogniser.resultHandler(partial: { _ in }, done: { _ in }, finish: {})
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                tap(buffer, AVAudioTime(sampleTime: 0, atRate: 16_000))
                handler(nil, NSError(domain: "test", code: 1))
                c.resume()
            }
        }
        let finished = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let h = OnDeviceRecogniser.resultHandler(partial: { _ in }, done: { _ in }, finish: { c.resume(returning: true) })
            DispatchQueue.global().async { h(nil, NSError(domain: "test", code: 2)) }
        }
        #expect(finished)
    }
}
