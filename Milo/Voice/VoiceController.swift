import AVFoundation
import Foundation
import Observation
import Speech

/// Speech recognition, behind a protocol so tests can drive it.
@MainActor protocol SpeechRecognising: AnyObject {
    /// True only if this device can recognise this language without a network.
    var isAvailableOffline: Bool { get }
    func requestPermission() async -> Bool
    /// Starts listening. `partial` receives the transcript so far; `done` the final text (or an error).
    func start(partial: @escaping @MainActor (String) -> Void, done: @escaping @MainActor (Result<String, Error>) -> Void) throws
    func stop()
    func cancel()
}

/// Speech synthesis, behind a protocol so tests can drive it.
@MainActor protocol SpeechSpeaking: AnyObject {
    var isSpeaking: Bool { get }
    func speak(_ text: String, finished: @escaping @MainActor () -> Void)
    func stopSpeaking()
}

enum VoiceError: Error, LocalizedError, Equatable {
    case notOffline, permissionDenied, microphoneBusy
    var errorDescription: String? {
        switch self {
        case .notOffline: "Offline speech recognition isn't available for English on this iPhone. Check Settings \u{2192} General \u{2192} Keyboard \u{2192} Dictation, or type instead."
        case .permissionDenied: "Milo needs microphone and speech recognition access for voice. You can allow it in the iPhone's Settings \u{2192} Milo."
        case .microphoneBusy: "The microphone is in use by something else (perhaps a call)."
        }
    }
}

/// Push-to-talk and spoken replies. No audio is ever stored: it's streamed to the on-device recogniser and dropped.
@MainActor @Observable
final class VoiceController {
    enum State: Equatable { case idle, listening, speaking }

    private(set) var state = State.idle
    private(set) var transcript = ""
    var problem: String?
    /// Read Milo's replies aloud.
    var speakReplies: Bool { didSet { defaults.set(speakReplies, forKey: Self.speakKey) } }

    private let recogniser: any SpeechRecognising
    private let speaker: any SpeechSpeaking
    private let defaults: UserDefaults
    private var onFinal: ((String) -> Void)?
    private static let speakKey = "voiceSpeakReplies"

    init(recogniser: any SpeechRecognising = OnDeviceRecogniser(), speaker: any SpeechSpeaking = Speaker(),
         defaults: UserDefaults = .standard) {
        self.recogniser = recogniser
        self.speaker = speaker
        self.defaults = defaults
        speakReplies = defaults.bool(forKey: Self.speakKey)
        observeInterruptions()
    }

    var canListen: Bool { recogniser.isAvailableOffline }

    // MARK: Listening (push to talk)

    /// Press: start listening. `send` gets the final text when the button is released.
    func beginListening(send: @escaping (String) -> Void) async {
        guard state != .listening else { return }
        stopSpeaking()
        guard recogniser.isAvailableOffline else { problem = VoiceError.notOffline.errorDescription; return }
        guard await recogniser.requestPermission() else { problem = VoiceError.permissionDenied.errorDescription; return }
        transcript = ""
        onFinal = send
        do {
            try recogniser.start(partial: { [weak self] text in self?.transcript = text },
                                 done: { [weak self] result in self?.finished(result) })
            state = .listening
        } catch {
            problem = (error as? LocalizedError)?.errorDescription ?? VoiceError.microphoneBusy.errorDescription
            state = .idle
        }
    }

    /// Release: stop and send what was heard.
    func endListening() {
        guard state == .listening else { return }
        recogniser.stop()
    }

    /// Slide away or interruption: discard.
    func cancelListening() {
        guard state == .listening else { return }
        onFinal = nil
        recogniser.cancel()
        state = .idle
        transcript = ""
    }

    private func finished(_ result: Result<String, Error>) {
        guard state == .listening else { return }
        state = .idle
        let send = onFinal
        onFinal = nil
        switch result {
        case .success(let text):
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { send?(clean) }
        case .failure:
            if !transcript.isEmpty { send?(transcript) }   // keep what was heard
        }
        transcript = ""
    }

    // MARK: Speaking

    func speak(_ text: String) {
        guard !text.isEmpty, state != .listening else { return }
        speaker.stopSpeaking()
        state = .speaking
        speaker.speak(Self.speakable(text)) { [weak self] in
            if self?.state == .speaking { self?.state = .idle }
        }
    }

    func stopSpeaking() {
        guard state == .speaking else { return }
        speaker.stopSpeaking()
        state = .idle
    }

    /// Drops citation markers like [1] that sound odd read aloud.
    static func speakable(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s?\[\d+\]"#, with: "", options: .regularExpression)
    }

    // MARK: Interruptions

    private func observeInterruptions() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            MainActor.assumeIsolated { self?.handleInterruption() }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated { self?.handleInterruption() }   // headphones unplugged: stop talking out loud
        }
    }

    /// A call, Siri or headphones being unplugged: stop cleanly.
    func handleInterruption() {
        cancelListening()
        stopSpeaking()
    }
}

// MARK: - System implementations

/// SFSpeechRecognizer with on-device recognition required, so audio never leaves the phone.
@MainActor final class OnDeviceRecogniser: SpeechRecognising {
    /// Off in talk mode, which holds one audio session for the whole conversation.
    var managesSession = true
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-GB")) ?? SFSpeechRecognizer()
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    var isAvailableOffline: Bool {
        guard let r = recognizer else { return false }
        return r.isAvailable && r.supportsOnDeviceRecognition
    }

    func requestPermission() async -> Bool {
        guard await Self.speechPermission() else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    // The system calls these back on its own background threads. They're built outside the main actor:
    // a closure written inside a @MainActor class is checked to run on the main thread, and Swift stops
    // the app the moment it doesn't (which is what crashed hold-to-talk on the iPhone).

    nonisolated static func speechPermission() async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in c.resume(returning: status == .authorized) }
        }
    }

    /// Feeds microphone audio to the recogniser. Runs on the audio thread.
    nonisolated static func tapBlock(feeding request: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
        nonisolated(unsafe) let request = request   // appending from the audio thread is what Apple's API expects
        return { @Sendable buffer, _ in request.append(buffer) }   // in memory only; nothing is written to disk
    }

    /// Receives transcripts on the recogniser's queue and hops to the main actor.
    nonisolated static func resultHandler(partial: @escaping @MainActor (String) -> Void,
                                          done: @escaping @MainActor (Result<String, Error>) -> Void,
                                          finish: @escaping @MainActor () -> Void) -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        { @Sendable result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failure = error.map { $0 as NSError }
            Task { @MainActor in
                if let text { partial(text) }
                if isFinal, let text { done(.success(text)); finish() }
                else if let failure { done(.failure(failure)); finish() }
            }
        }
    }

    func start(partial: @escaping @MainActor (String) -> Void, done: @escaping @MainActor (Result<String, Error>) -> Void) throws {
        guard let recognizer else { throw VoiceError.notOffline }
        if managesSession {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true   // never send audio to a server
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        self.request = request

        let input = engine.inputNode
        input.removeTap(onBus: 0)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceError.microphoneBusy }
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.tapBlock(feeding: request))
        engine.prepare()
        try engine.start()

        task = recognizer.recognitionTask(with: request,
                                          resultHandler: Self.resultHandler(partial: partial, done: done) { [weak self] in self?.teardown() })
    }

    func stop() {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()   // the recogniser then delivers the final result
    }

    func cancel() {
        task?.cancel()
        teardown()
    }

    private func teardown() {
        if engine.isRunning { engine.stop(); engine.inputNode.removeTap(onBus: 0) }
        request = nil
        task = nil
        if managesSession { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }
}

/// AVSpeechSynthesizer with a British English voice. Works offline.
@MainActor final class Speaker: NSObject, SpeechSpeaking, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var finished: (@MainActor () -> Void)?

    override init() {
        super.init()
        synth.delegate = self
    }

    var isSpeaking: Bool { synth.isSpeaking }

    func speak(_ text: String, finished: @escaping @MainActor () -> Void) {
        self.finished = finished
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        let u = AVSpeechUtterance(string: text)
        u.voice = VoiceCatalog.voice(UserDefaults.standard.string(forKey: VoiceCatalog.defaultsKey))
        u.rate = AVSpeechUtteranceDefaultSpeechRate
        synth.speak(u)
    }

    func stopSpeaking() { synth.stopSpeaking(at: .immediate) }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.done() }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.done() }
    }

    private func done() {
        let f = finished
        finished = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        f?()
    }
}
