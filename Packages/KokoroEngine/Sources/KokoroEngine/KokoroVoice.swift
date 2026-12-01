import Foundation
import KokoroSwift
import MLX

/// Kokoro-82M speech, from a folder the user copied in. All work is serialised on this actor, and callers
/// must not run it while another MLX model is generating (MLX isn't safe to use from two places at once).
public actor KokoroVoice {
    public static let modelFile = "kokoro-v1_0.safetensors"
    public static let voicesFile = "voices.safetensors"
    public static let modelBytes = 327_115_152
    public static let modelSHA256 = "4e9ecdf03b8b6cf906070390237feda473dc13327cb8d56a43deaa374c02acd8"
    public static let sampleRate = Double(KokoroTTS.Constants.samplingRate)

    public enum Problem: Error, LocalizedError, Equatable {
        case missingFiles, unknownVoice(String), tooLong
        public var errorDescription: String? {
            switch self {
            case .missingFiles: "The Kokoro folder needs \(KokoroVoice.modelFile) and \(KokoroVoice.voicesFile)."
            case .unknownVoice(let v): "There's no Kokoro voice called \(v)."
            case .tooLong: "That sentence is too long to say in one go."
            }
        }
    }

    private let folder: URL
    private var tts: KokoroTTS?
    private var voices: [String: MLXArray] = [:]

    public init(folder: URL) { self.folder = folder }

    /// True if the folder looks like a Kokoro voice folder.
    public static func isVoiceFolder(_ url: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: url.appending(path: modelFile).path) && fm.fileExists(atPath: url.appending(path: voicesFile).path)
    }

    /// Voice names in the folder, e.g. "bf_emma". British voices start with "b", American with "a".
    public static func voiceNames(in folder: URL) -> [String] {
        guard let arrays = try? MLX.loadArrays(url: folder.appending(path: voicesFile)) else { return [] }
        return arrays.keys.sorted()
    }

    public var isLoaded: Bool { tts != nil }

    public func load() throws {
        guard tts == nil else { return }
        guard Self.isVoiceFolder(folder) else { throw Problem.missingFiles }
        voices = try MLX.loadArrays(url: folder.appending(path: Self.voicesFile))
        tts = KokoroTTS(modelPath: folder.appending(path: Self.modelFile), g2p: .misaki)
    }

    public func unload() {
        tts = nil
        voices = [:]
        Memory.clearCache()
    }

    /// 24 kHz mono samples for one sentence.
    public func speak(_ text: String, voice: String, speed: Float = 1.0) throws -> [Float] {
        try load()
        guard let tts else { throw Problem.missingFiles }
        guard let style = voices[voice] else { throw Problem.unknownVoice(voice) }
        do {
            let (samples, _) = try tts.generateAudio(voice: style, language: voice.hasPrefix("a") ? .enUS : .enGB, text: text, speed: speed)
            return samples
        } catch KokoroTTS.KokoroTTSError.tooManyTokens {
            throw Problem.tooLong
        }
    }
}
