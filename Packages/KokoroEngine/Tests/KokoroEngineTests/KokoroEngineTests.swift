import AVFoundation
import Foundation
import Testing
@testable import KokoroEngine

struct KokoroEngineTests {
    /// The developer's copy of the model, if present: <project>/Models/Kokoro-82M. Never bundled.
    static let modelFolder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Models/Kokoro-82M")
    static var haveModel: Bool { KokoroVoice.isVoiceFolder(modelFolder) }

    @Test func aFolderWithoutTheFilesIsNotAVoiceFolder() {
        #expect(!KokoroVoice.isVoiceFolder(FileManager.default.temporaryDirectory))
    }

    @Test(.enabled(if: haveModel)) func britishVoicesAreListed() {
        let names = KokoroVoice.voiceNames(in: Self.modelFolder)
        #expect(names.count == 28)
        #expect(names.contains("bf_emma") && names.contains("bm_george"))
    }

    /// Real synthesis with the real model. Writes samples to <project>/build/kokoro-samples for listening.
    @Test(.enabled(if: haveModel)) func speaksRealAudio() async throws {
        let voice = KokoroVoice(folder: Self.modelFolder)
        let out = Self.modelFolder.deletingLastPathComponent().deletingLastPathComponent().appending(path: "build/kokoro-samples")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let text = "Hello, I'm Milo. It's lovely to talk to you properly at last. What shall we do today?"
        for name in ["bf_emma", "bm_george", "bf_isabella", "bm_fable"] {
            let start = Date()
            let samples = try await voice.speak(text, voice: name)
            let took = Date().timeIntervalSince(start)
            let seconds = Double(samples.count) / KokoroVoice.sampleRate
            #expect(seconds > 3 && seconds < 15, "\(name): \(seconds) s of audio")
            let finite = samples.allSatisfy { $0.isFinite }
            #expect(finite)
            let loud = samples.map { abs($0) }.max() ?? 0
            #expect(loud > 0.05 && loud <= 1.5, "\(name): peak \(loud)")
            print("KOKORO \(name): \(String(format: "%.1f", seconds)) s of audio in \(String(format: "%.2f", took)) s")

            let format = AVAudioFormat(standardFormatWithSampleRate: KokoroVoice.sampleRate, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
            buffer.frameLength = buffer.frameCapacity
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            let file = try AVAudioFile(forWriting: out.appending(path: "\(name).wav"), settings: format.settings)
            try file.write(from: buffer)
        }
        do { _ = try await voice.speak("Hi", voice: "nobody"); Issue.record("unknown voice accepted") }
        catch { #expect(error as? KokoroVoice.Problem == .unknownVoice("nobody")) }
    }
}
