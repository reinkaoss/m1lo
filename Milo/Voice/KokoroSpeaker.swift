import AIEngine
import AVFoundation
import CryptoKit
import Foundation
import KokoroEngine
import Observation

/// The Kokoro voice the user copied in: finding it in Milo's folder, checking it, installing and removing it.
/// Like language models, it is never downloaded by the app and never included in backups.
@MainActor @Observable
final class KokoroLibrary {
    enum Activity: Equatable { case idle, installing }

    private(set) var isInstalled = false
    private(set) var voiceNames: [String] = []
    /// A Kokoro folder sitting in Milo's folder in Files, ready to install.
    private(set) var waiting: URL?
    private(set) var activity = Activity.idle
    var problem: String?

    /// Where the installed voice lives.
    let home: URL?
    private let dropFolder: URL?
    private let expectedBytes: Int
    private let expectedSHA256: String

    init(home: URL?, dropFolder: URL?, expectedBytes: Int = KokoroVoice.modelBytes, expectedSHA256: String = KokoroVoice.modelSHA256) {
        self.home = home
        self.dropFolder = dropFolder
        self.expectedBytes = expectedBytes
        self.expectedSHA256 = expectedSHA256
        refresh()
    }

    static func live() -> KokoroLibrary {
        let fm = FileManager.default
        let support = try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let documents = try? fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return KokoroLibrary(home: support?.appending(path: "Voices/Kokoro", directoryHint: .isDirectory),
                             dropFolder: documents?.appending(path: "Models", directoryHint: .isDirectory))
    }

    /// The simulator can't run MLX models, so Kokoro is only usable on an iPhone.
    var canSpeak: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        isInstalled
        #endif
    }

    func refresh() {
        isInstalled = home.map(KokoroVoice.isVoiceFolder) ?? false
        voiceNames = isInstalled ? (home.map(Self.names) ?? []) : []
        waiting = isInstalled ? nil : findWaiting()
    }

    /// Reading the names needs MLX, which the simulator doesn't have.
    private static func names(in folder: URL) -> [String] {
        #if targetEnvironment(simulator)
        []
        #else
        KokoroVoice.voiceNames(in: folder)
        #endif
    }

    /// A folder with the two Kokoro files, at most two levels down in Milo's Models folder.
    private func findWaiting() -> URL? {
        guard let drop = dropFolder else { return nil }
        let fm = FileManager.default
        func folders(in dir: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        }
        for dir in folders(in: drop) {
            if KokoroVoice.isVoiceFolder(dir) { return dir }
            if let inner = folders(in: dir).first(where: KokoroVoice.isVoiceFolder) { return inner }
        }
        return nil
    }

    /// Checks the model file is exactly the one Milo expects (size and SHA-256), then moves the folder in.
    /// The check matters: a different file with the same name would crash the voice when loaded.
    func install() async {
        guard let source = waiting, let home, activity == .idle else { return }
        activity = .installing
        defer { activity = .idle; refresh() }
        let model = source.appending(path: KokoroVoice.modelFile)
        let bytes = (try? model.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let wanted = expectedSHA256
        let hash = bytes == expectedBytes ? await Task.detached(priority: .userInitiated) { Self.sha256(of: model) }.value : nil
        guard bytes == expectedBytes, hash == wanted else {
            problem = "That isn't the Kokoro model Milo expects. It needs \(KokoroVoice.modelFile) (327 MB) from the Kokoro-82M folder, unchanged."
            return
        }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: home.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: home.path) { try fm.removeItem(at: home) }
            try fm.moveItem(at: source, to: home)
            var folder = home
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
        } catch { problem = error.localizedDescription }
    }

    func delete() {
        guard let home else { return }
        try? FileManager.default.removeItem(at: home)
        refresh()
    }

    nonisolated static func sha256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try? handle.read(upToCount: 4 * 1_048_576), !data.isEmpty { hasher.update(data: data) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Names

    static let prefix = "kokoro:"

    /// "bf_emma" → "Emma (Kokoro), British English".
    static func label(_ name: String) -> String {
        let person = name.split(separator: "_").last.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? name
        return "\(person) (Kokoro), \(name.hasPrefix("b") ? "British" : "American") English"
    }

    /// British voices first, then American, alphabetical within each.
    var sortedVoices: [String] {
        voiceNames.sorted { a, b in
            if a.hasPrefix("b") != b.hasPrefix("b") { return a.hasPrefix("b") }
            return (a.split(separator: "_").last ?? "") < (b.split(separator: "_").last ?? "")
        }
    }
}

/// Speaks sentences with Kokoro. Sentences are generated one after another and played back to back,
/// so the next one is being made while the current one plays.
@MainActor final class KokoroSentenceSpeaker: SentenceSpeaking {
    let waitsForWholeReply = true   // MLX can't run the language model and the voice at the same moment

    private let voice: KokoroVoice
    private let voiceName: () -> String
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: KokoroVoice.sampleRate, channels: 1)!
    private var pending: [String] = []
    private var worker: Task<Void, Never>?
    private var playing = 0
    private var drained: [@MainActor () -> Void] = []
    private var generation = 0
    /// A sentence Kokoro couldn't say (the caller can say it with the system voice).
    var onFailure: (@MainActor (String) -> Void)?

    init(folder: URL, voiceName: @escaping () -> String) {
        voice = KokoroVoice(folder: folder)
        self.voiceName = voiceName
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    func prepare() async { try? await voice.load() }

    func shutDown() {
        stopAll()
        engine.stop()
        Task { await voice.unload() }
    }

    func enqueue(_ sentence: String) {
        pending.append(sentence)
        guard worker == nil else { return }
        let mine = generation
        worker = Task { [weak self] in
            while let self, mine == self.generation, !self.pending.isEmpty {
                let sentence = self.pending.removeFirst()
                do {
                    let voice = self.voice, name = self.voiceName()
                    let samples = try await ModelGate.shared.run { try await voice.speak(sentence, voice: name) }
                    guard mine == self.generation else { return }
                    self.play(samples, mine)
                } catch {
                    guard mine == self.generation else { return }
                    self.onFailure?(sentence)
                }
            }
            guard let self, mine == self.generation else { return }
            self.worker = nil
            self.checkDrained()
        }
    }

    func whenDrained(_ done: @escaping @MainActor () -> Void) {
        drained.append(done)
        checkDrained()
    }

    func stopAll() {
        generation += 1
        pending = []
        worker?.cancel()
        worker = nil
        playing = 0
        drained = []
        player.stop()
    }

    private func play(_ samples: [Float], _ mine: Int) {
        guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        do { if !engine.isRunning { try engine.start() } } catch { return }
        playing += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack,
                              completionHandler: Self.played { [weak self] in
            guard let self, mine == self.generation else { return }
            self.playing = max(0, self.playing - 1)
            self.checkDrained()
        })
        if !player.isPlaying { player.play() }
    }

    /// Built outside the main actor: the system calls this back on an audio thread.
    nonisolated private static func played(_ done: @escaping @MainActor () -> Void) -> @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void {
        { @Sendable _ in Task { @MainActor in done() } }
    }

    private func checkDrained() {
        guard pending.isEmpty, worker == nil, playing == 0, !drained.isEmpty else { return }
        let callbacks = drained
        drained = []
        for c in callbacks { c() }
    }
}

/// Talk mode's voice: Kokoro when it's installed and chosen, otherwise the best iOS voice.
@MainActor final class RoutingSentenceSpeaker: SentenceSpeaking {
    private let system: SystemSentenceSpeaker
    private let library: KokoroLibrary
    private let voiceID: () -> String?
    private var kokoro: KokoroSentenceSpeaker?

    init(library: KokoroLibrary, voiceID: @escaping () -> String?) {
        self.library = library
        self.voiceID = voiceID
        system = SystemSentenceSpeaker(voiceID: voiceID)
    }

    /// The Kokoro voice name if that's what's chosen and it can run here.
    private var chosenKokoro: String? {
        guard library.canSpeak, let id = voiceID(), id.hasPrefix(KokoroLibrary.prefix) else { return nil }
        let name = String(id.dropFirst(KokoroLibrary.prefix.count))
        return library.voiceNames.contains(name) ? name : nil
    }

    private var active: KokoroSentenceSpeaker? {
        guard let name = chosenKokoro, let home = library.home else { return nil }
        if kokoro == nil {
            let k = KokoroSentenceSpeaker(folder: home) { [weak self] in self?.chosenKokoro ?? name }
            k.onFailure = { [weak self] sentence in self?.system.enqueue(sentence) }   // never go silent
            kokoro = k
        }
        return kokoro
    }

    var waitsForWholeReply: Bool { chosenKokoro != nil }

    func prepare() async { await active?.prepare() }

    func shutDown() {
        kokoro?.shutDown()
        kokoro = nil
    }

    func enqueue(_ sentence: String) {
        if let k = active { k.enqueue(sentence) } else { system.enqueue(sentence) }
    }

    func whenDrained(_ done: @escaping @MainActor () -> Void) {
        if let k = kokoro { k.whenDrained { [system] in system.whenDrained(done) } } else { system.whenDrained(done) }
    }

    func stopAll() {
        kokoro?.stopAll()
        system.stopAll()
    }
}
