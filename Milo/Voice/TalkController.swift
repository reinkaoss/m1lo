import AVFoundation
import Foundation
import Observation

/// Speaks text a sentence at a time, in order. Talk mode's voice: the best iOS voice today, Kokoro later.
@MainActor protocol SentenceSpeaking: AnyObject {
    func enqueue(_ sentence: String)
    /// Called once everything queued so far has been spoken (straight away if nothing is queued).
    func whenDrained(_ done: @escaping @MainActor () -> Void)
    func stopAll()
    /// True for a voice that runs on MLX: it can't speak while the language model is still writing,
    /// so the whole reply is written first.
    var waitsForWholeReply: Bool { get }
    /// Loads whatever the voice needs, before the conversation starts.
    func prepare() async
    /// Frees it again when the conversation ends.
    func shutDown()
}

extension SentenceSpeaking {
    var waitsForWholeReply: Bool { false }
    func prepare() async {}
    func shutDown() {}
}

/// The audio session for a whole conversation: record and play at once, through the speaker.
@MainActor protocol TalkAudioSession: AnyObject {
    func begin() throws
    func end()
}

/// Hands-free conversation: listen until you pause, send, speak the reply as it's written, listen again.
///
/// - Milo never listens while speaking, so it can't hear itself. Tap to interrupt.
/// - A pending card ("Shall I set this?") can be answered by saying yes or no.
/// - Nothing is recorded: audio goes to the on-device recogniser and is dropped.
@MainActor @Observable
final class TalkController {
    enum State: Equatable { case off, listening, thinking, speaking }

    private(set) var state = State.off
    /// What you're saying, live.
    private(set) var heard = ""
    /// What Milo is saying.
    private(set) var reply = ""
    var problem: String?

    /// The silence that ends your turn.
    var pause: Duration = .milliseconds(1300)
    /// With nothing said for this long, talk mode ends by itself.
    var giveUpAfter: Duration = .seconds(45)
    /// How often the reply is checked for finished sentences while it's being written.
    var pollEvery: Duration = .milliseconds(120)

    private let chat: ChatStore
    private let recogniser: any SpeechRecognising
    private let speaker: any SentenceSpeaking
    private let session: (any TalkAudioSession)?
    private var turn = 0
    private var silence: Task<Void, Never>?
    private var idle: Task<Void, Never>?
    private var replying: Task<Void, Never>?
    /// A card waiting for a spoken yes or no.
    private var pendingCard: (card: ActionCard, messageID: UUID)?

    init(chat: ChatStore, recogniser: any SpeechRecognising, speaker: any SentenceSpeaking, session: (any TalkAudioSession)?) {
        self.chat = chat
        self.recogniser = recogniser
        self.speaker = speaker
        self.session = session
        guard session != nil else { return }
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            MainActor.assumeIsolated { self?.handleInterruption() }   // a call or Siri: end talk mode cleanly
        }
    }

    /// A card is waiting for a spoken yes or no.
    var awaitingAnswer: Bool { pendingCard != nil }

    var isOn: Bool { state != .off }
    /// True while the voice shares MLX with the language model, so nothing else should use the model.
    var voiceNeedsTheModelQuiet: Bool { isOn && speaker.waitsForWholeReply }
    /// Called as talk mode starts, before the voice loads (e.g. to stop background model work).
    var beforeStart: (@MainActor () -> Void)?

    // MARK: Control

    func start() async {
        guard state == .off else { return }
        guard recogniser.isAvailableOffline else { problem = VoiceError.notOffline.errorDescription; return }
        guard await recogniser.requestPermission() else { problem = VoiceError.permissionDenied.errorDescription; return }
        do { try session?.begin() } catch { problem = VoiceError.microphoneBusy.errorDescription; return }
        state = .thinking   // shown as "Getting ready…" while the voice loads
        reply = ""
        beforeStart?()
        await speaker.prepare()
        guard state == .thinking else { return }   // ended while getting ready
        listen()
    }

    func stop() {
        guard state != .off else { return }
        turn += 1
        cancelTimers()
        replying?.cancel()
        recogniser.cancel()
        speaker.stopAll()
        if chat.phase != .idle { chat.stop() }
        speaker.shutDown()
        session?.end()
        state = .off
        heard = ""
        pendingCard = nil
    }

    /// The big button. Listening: send what you've said now. Thinking or speaking: stop Milo and listen.
    func tap() {
        switch state {
        case .off: Task { await start() }
        case .listening: if !heard.isEmpty { cancelTimers(); recogniser.stop() }
        case .thinking, .speaking: interrupt()
        }
    }

    func interrupt() {
        guard state == .thinking || state == .speaking else { return }
        replying?.cancel()
        speaker.stopAll()
        if chat.phase != .idle { chat.stop() }
        listen()
    }

    /// A call, Siri or headphones being unplugged.
    func handleInterruption() { stop() }

    // MARK: Listening

    private func listen() {
        turn += 1
        let id = turn
        cancelTimers()
        state = .listening
        heard = ""
        do {
            try recogniser.start(
                partial: { [weak self] text in
                    guard let self, self.turn == id, self.state == .listening else { return }
                    self.heard = text
                    self.waitForPause(id)
                },
                done: { [weak self] result in
                    guard let self, self.turn == id, self.state == .listening else { return }
                    self.finishedHearing(result)
                })
        } catch {
            problem = VoiceError.microphoneBusy.errorDescription
            stop()
            return
        }
        idle = Task { [weak self, giveUpAfter] in
            try? await Task.sleep(for: giveUpAfter)
            guard let self, !Task.isCancelled, self.turn == id, self.state == .listening, self.heard.isEmpty else { return }
            self.stop()   // nobody's talking: stop listening rather than keep the microphone on
        }
    }

    /// Each new word restarts the countdown; a long enough pause ends your turn.
    private func waitForPause(_ id: Int) {
        idle?.cancel()
        silence?.cancel()
        silence = Task { [weak self, pause] in
            try? await Task.sleep(for: pause)
            guard let self, !Task.isCancelled, self.turn == id, self.state == .listening, !self.heard.isEmpty else { return }
            self.recogniser.stop()   // the recogniser then delivers the final text
        }
    }

    private func finishedHearing(_ result: Result<String, Error>) {
        cancelTimers()
        let text: String = switch result {
        case .success(let t): t
        case .failure: heard   // keep what was heard
        }
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty else { return listen() }
        heard = said
        if let pending = pendingCard, let answer = Self.yesOrNo(said) {
            pendingCard = nil
            chat.respond(to: pending.card, in: pending.messageID, accept: answer)
            state = .speaking
            reply = answer ? "Done." : "Okay, I won't."
            speakAndListen([reply])
            return
        }
        pendingCard = nil
        respond(to: said)
    }

    // MARK: Replying

    private func respond(to text: String) {
        guard chat.canSend else { problem = "Milo is still busy with the last message."; return listen() }
        let id = turn
        state = .thinking
        reply = ""
        chat.send(text)
        replying = Task { [weak self] in await self?.follow(id) }
    }

    /// Speaks finished sentences while the reply is still being written, then the rest.
    private func follow(_ id: Int) async {
        var spokenUpTo = 0
        var replyID: UUID?
        while !Task.isCancelled, turn == id {
            let done = chat.phase == .idle
            if let m = chat.messages.last, m.role == .assistant {
                if replyID == nil { replyID = m.id }
                if m.id == replyID {
                    reply = m.text
                    // A card is read out once, briefly, below; not as "Shall I add this?" plus every detail.
                    let hasCard = m.context?.card?.status == .pending
                    if !hasCard, done || !speaker.waitsForWholeReply {
                        let (sentences, upTo) = SpokenText.sentences(in: m.text, from: spokenUpTo, final: done)
                        spokenUpTo = upTo
                        for s in sentences { say(s) }
                    }
                }
            }
            if done { break }
            try? await Task.sleep(for: pollEvery)
        }
        guard !Task.isCancelled, turn == id else { return }
        if let m = chat.messages.last, m.role == .assistant, m.id == replyID {
            if m.state == .failed { say("Sorry, something went wrong there.") }
            if let card = m.context?.card, card.status == .pending {
                pendingCard = (card, m.id)
                say(SpokenText.question(for: card))
            }
        }
        if state == .thinking { say("Sorry, I didn't catch an answer.") }   // nothing came back
        speaker.whenDrained { [weak self] in
            guard let self, self.turn == id, self.state == .speaking else { return }
            self.listen()
        }
    }

    private func say(_ sentence: String) {
        let clean = SpokenText.clean(sentence)
        guard !clean.isEmpty else { return }
        state = .speaking
        speaker.enqueue(clean)
    }

    private func speakAndListen(_ sentences: [String]) {
        let id = turn
        for s in sentences { say(s) }
        speaker.whenDrained { [weak self] in
            guard let self, self.turn == id, self.state == .speaking else { return }
            self.listen()
        }
    }

    private func cancelTimers() {
        silence?.cancel(); silence = nil
        idle?.cancel(); idle = nil
    }

    static func yesOrNo(_ text: String) -> Bool? {
        let t = text.lowercased()
        if t.range(of: #"^\W*(yes|yeah|yep|yup|sure|ok|okay|do it|please do|go ahead|set it|add it|send it|sounds good|correct)\b"#,
                   options: .regularExpression) != nil { return true }
        if t.range(of: #"^\W*(no|nope|nah|cancel|don'?t|not now|never mind|leave it|stop)\b"#, options: .regularExpression) != nil { return false }
        return nil
    }
}

// MARK: - Text for speaking

enum SpokenText {
    /// Complete sentences after `offset` characters, and the new offset. With `final`, the remainder too.
    static func sentences(in text: String, from offset: Int, final: Bool) -> ([String], Int) {
        guard offset < text.count else { return ([], offset) }
        let rest = String(text.dropFirst(offset))
        var out: [String] = []
        var consumed = 0
        var start = rest.startIndex
        // A sentence ends at . ! ? … (plus closing quotes or brackets) followed by a space, or at a line break.
        let pattern = #"[.!?…]+["'”’)\]]*\s+|\n+"#
        var search = rest.startIndex
        while let r = rest.range(of: pattern, options: .regularExpression, range: search..<rest.endIndex) {
            let piece = String(rest[start..<r.upperBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { out.append(piece) }
            consumed = rest.distance(from: rest.startIndex, to: r.upperBound)
            start = r.upperBound
            search = r.upperBound
        }
        if final {
            let tail = String(rest[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { out.append(tail) }
            consumed = rest.count
        }
        return (out, offset + consumed)
    }

    /// A card as one short spoken question: "Meeting, Friday at 1 pm. Add it?"
    static func question(for card: ActionCard, now: Date = .now, calendar: Calendar = .current) -> String {
        switch card.kind {
        case .calendarEvent:
            guard let d = card.decodePayload(EventDraft.self) else { break }
            return "\(d.title), \(when(d.start, now: now, calendar: calendar)). Add it?"
        case .reminder:
            guard let d = card.decodePayload(ReminderDraft.self), d.recurrence == .none else { return "\(card.title), \(card.detail). Set it?" }
            return "\(d.title), \(when(d.date, now: now, calendar: calendar)). Set it?"
        case .messageDraft:
            return "\(card.title): \(card.detail) Open it in Messages?"
        case .memory: break
        }
        return "\(card.title). Yes or no?"
    }

    /// "today at 1 pm", "tomorrow at 9:30 am", "Friday at 1 pm", "Friday 11 December at 1 pm".
    static func when(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB"); f.calendar = calendar; f.timeZone = calendar.timeZone
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let hour = (c.hour ?? 0) % 12 == 0 ? 12 : (c.hour ?? 0) % 12
        let minutes = (c.minute ?? 0) == 0 ? "" : String(format: ":%02d", c.minute ?? 0)
        let time = "\(hour)\(minutes) \((c.hour ?? 0) < 12 ? "am" : "pm")"
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        let day: String
        switch days {
        case 0: day = "today"
        case 1: day = "tomorrow"
        case 2...6: f.dateFormat = "EEEE"; day = f.string(from: date)
        default: f.dateFormat = "EEEE d MMMM"; day = f.string(from: date)
        }
        return "\(day) at \(time)"
    }

    /// Strips what sounds wrong read aloud: markdown, citation markers, links and list bullets.
    static func clean(_ s: String) -> String {
        var t = s
        t = t.replacingOccurrences(of: #"\s?\[\d+\]"#, with: "", options: .regularExpression)                    // [1]
        t = t.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)       // [text](url)
        t = t.replacingOccurrences(of: #"https?://\S+"#, with: "a link", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?m)^\s*([-*•]|\d+\.)\s+"#, with: "", options: .regularExpression)     // bullets
        t = t.replacingOccurrences(of: #"[*_#`>]+"#, with: "", options: .regularExpression)                      // markdown
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - System implementations

/// The best voice iOS has on this phone. Premium and Enhanced voices are free downloads in
/// Settings → Accessibility → Spoken Content → Voices, and they work offline.
enum VoiceCatalog {
    static let defaultsKey = "voiceIdentifier"

    static func englishVoices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { a, b in
                if rank(a) != rank(b) { return rank(a) > rank(b) }
                if (a.language == "en-GB") != (b.language == "en-GB") { return a.language == "en-GB" }
                return a.name < b.name
            }
    }

    static func rank(_ v: AVSpeechSynthesisVoice) -> Int {
        switch v.quality { case .premium: 3; case .enhanced: 2; default: 1 }
    }

    static func voice(_ identifier: String?) -> AVSpeechSynthesisVoice? {
        identifier.flatMap(AVSpeechSynthesisVoice.init(identifier:)) ?? englishVoices().first ?? AVSpeechSynthesisVoice(language: "en-GB")
    }

    static func label(_ v: AVSpeechSynthesisVoice) -> String {
        let quality = switch v.quality { case .premium: " (Premium)"; case .enhanced: " (Enhanced)"; default: "" }
        let accent = Locale(identifier: "en_GB").localizedString(forIdentifier: v.language.replacingOccurrences(of: "-", with: "_")) ?? v.language
        return "\(v.name)\(quality), \(accent)"
    }
}

@MainActor final class SystemSentenceSpeaker: NSObject, SentenceSpeaking, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var queued = 0
    private var drained: [@MainActor () -> Void] = []
    private let voiceID: () -> String?

    init(voiceID: @escaping () -> String?) {
        self.voiceID = voiceID
        super.init()
        synth.delegate = self
        synth.usesApplicationAudioSession = true   // talk mode keeps one session for listening and speaking
    }

    func enqueue(_ sentence: String) {
        let u = AVSpeechUtterance(string: sentence)
        u.voice = VoiceCatalog.voice(voiceID())
        u.rate = AVSpeechUtteranceDefaultSpeechRate
        u.postUtteranceDelay = 0.05
        queued += 1
        synth.speak(u)
    }

    func whenDrained(_ done: @escaping @MainActor () -> Void) {
        if queued == 0 { done() } else { drained.append(done) }
    }

    func stopAll() {
        drained = []
        queued = 0
        synth.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finishedOne() }
    }

    private func finishedOne() {
        queued = max(0, queued - 1)
        guard queued == 0 else { return }
        let callbacks = drained
        drained = []
        for c in callbacks { c() }
    }
}

@MainActor final class SystemTalkSession: TalkAudioSession {
    func begin() throws {
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP, .duckOthers])
        try s.setActive(true)
    }
    func end() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
