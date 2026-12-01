import AIEngine
import Foundation
import MLXLLM
import MLXLMCommon
import SwiftUI

/// Spike: Milo's LocalModelProvider backed by MLX, loading only from a local folder.
actor MLXModelProvider: LocalModelProvider {
    private let directory: URL
    private let tokenizerLoader: any TokenizerLoader
    private var container: ModelContainer?
    private var generation = 0

    init(directory: URL, tokenizerLoader: any TokenizerLoader) {
        self.directory = directory; self.tokenizerLoader = tokenizerLoader
    }

    private func loaded() async throws -> ModelContainer {
        if let container { return container }
        let c = try await loadModelContainer(from: directory, using: tokenizerLoader)
        container = c
        return c
    }

    nonisolated func generate(prompt: PromptPackage, options: GenerationOptions) -> AsyncThrowingStream<GenerationEvent, Error> {
        let (stream, out) = AsyncThrowingStream.makeStream(of: GenerationEvent.self)
        let task = Task { await self.run(prompt, options, out) }
        out.onTermination = { _ in task.cancel() }
        return stream
    }

    private func run(_ prompt: PromptPackage, _ options: GenerationOptions, _ out: AsyncThrowingStream<GenerationEvent, Error>.Continuation) async {
        generation += 1
        let mine = generation
        do {
            let model = try await loaded()
            var params = GenerateParameters()
            params.maxTokens = options.maxTokens
            params.temperature = Float(options.temperature)
            let session = ChatSession(model, instructions: prompt.system, generateParameters: params)
            let history = prompt.messages.dropLast().map { m -> Chat.Message in
                m.role == .assistant ? .assistant(m.text) : .user(m.text)
            }
            let last = prompt.messages.last?.text ?? ""
            var count = 0
            for try await chunk in session.streamResponse(to: Array(history) + [.user(last)]) {
                guard generation == mine, !Task.isCancelled else { out.yield(.finished(.cancelled)); out.finish(); return }
                out.yield(.token(chunk)); count += 1
            }
            out.yield(.finished(count >= options.maxTokens ? .maxTokens : .completed)); out.finish()
        } catch {
            out.finish(throwing: error)
        }
    }

    func cancel() { generation += 1 }
    nonisolated var status: AsyncStream<ModelStatus> { AsyncStream { $0.yield(.ready) } }
}

struct SpikeView: View {
    let provider: MLXModelProvider
    @State private var text = ""
    var body: some View {
        ScrollView { Text(text) }
            .task {
                let dir = URL.applicationSupportDirectory.appending(path: "Models/qwen")
                do {
                    for try await e in provider.generate(prompt: .init(system: "You are Milo.", messages: [.init(role: .user, text: "Hi")]), options: .init()) {
                        if case .token(let t) = e { text += t }
                    }
                } catch { text = "\(error)" }
                _ = dir
            }
    }
}
