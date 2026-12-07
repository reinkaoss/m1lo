import AIEngine
import Foundation
import MLX
import MLXLLM
import MLXLMCommon

public enum MLXModelError: Error, LocalizedError, Equatable {
    case simulator
    case notEnoughMemory(available: Int, needed: Int)

    public var errorDescription: String? {
        switch self {
        case .simulator:
            "Real models need an iPhone; the simulator can only use the practice brain."
        case .notEnoughMemory(let a, let n):
            "There isn't enough free memory to load the model (\(Self.gb(a)) free, about \(Self.gb(n)) needed). Close other apps and try again, or check the memory entitlement is active."
        }
    }
    static func gb(_ b: Int) -> String { String(format: "%.1f GB", Double(b) / 1_073_741_824) }
}

/// Diagnostics for the model manager.
public struct MLXDiagnostics: Sendable {
    public var isLoaded: Bool
    public var loadSeconds: Double?
    public var activeMemoryBytes: Int
    public var peakMemoryBytes: Int
    public var cacheMemoryBytes: Int
}

/// Milo's `LocalModelProvider` on MLX. Loads lazily from a local folder, never downloads.
public actor MLXModelProvider: LocalModelProvider {
    public let directory: URL
    private let weightsBytes: Int
    private var container: ModelContainer?
    private var loadSeconds: Double?
    private var generation = 0
    private var current = ModelStatus.ready
    private var observers: [UUID: AsyncStream<ModelStatus>.Continuation] = [:]

    public init(directory: URL, weightsBytes: Int) {
        self.directory = directory
        self.weightsBytes = weightsBytes
        // No MLX calls here: touching MLX starts the Metal device, which aborts in the simulator.
    }

    /// MLX is only ever touched after this point, on a real device with a model loading or loaded.
    private static let gpuAvailable: Bool = {
        #if targetEnvironment(simulator)
        false
        #else
        true
        #endif
    }()

    // MARK: Loading

    private func loaded() async throws -> ModelContainer {
        if let container { return container }
        #if targetEnvironment(simulator)
        throw MLXModelError.simulator
        #else
        let needed = DeviceMemory.estimatedNeed(weightsBytes: weightsBytes)
        if let available = DeviceMemory.available(), available < needed {
            throw MLXModelError.notEnoughMemory(available: available, needed: needed)
        }
        set(.loading)
        Memory.cacheLimit = 32 * 1_048_576   // keep MLX's buffer cache small on a phone
        let start = Date.now
        do {
            let c = try await loadModelContainer(from: directory, using: LocalTokenizerLoader())
            container = c
            loadSeconds = Date.now.timeIntervalSince(start)
            set(.ready)
            return c
        } catch {
            set(.unavailable(error.localizedDescription))
            throw error
        }
        #endif
    }

    /// Loads ahead of the first message so the first reply isn't slowed by loading.
    public func preload() async throws { _ = try await loaded() }

    /// Frees the model's memory. The next message reloads it.
    public func unload() {
        generation += 1
        let wasLoaded = container != nil
        container = nil
        if wasLoaded && Self.gpuAvailable { Memory.clearCache() }
        set(.ready)
    }

    public var isLoaded: Bool { container != nil }

    public func diagnostics() -> MLXDiagnostics {
        guard container != nil, Self.gpuAvailable else {
            return MLXDiagnostics(isLoaded: false, loadSeconds: loadSeconds, activeMemoryBytes: 0, peakMemoryBytes: 0, cacheMemoryBytes: 0)
        }
        return MLXDiagnostics(isLoaded: true, loadSeconds: loadSeconds,
                              activeMemoryBytes: Memory.activeMemory, peakMemoryBytes: Memory.peakMemory,
                              cacheMemoryBytes: Memory.cacheMemory)
    }

    // MARK: LocalModelProvider

    public nonisolated func generate(prompt: PromptPackage, options: GenerationOptions) -> AsyncThrowingStream<GenerationEvent, Error> {
        let (stream, out) = AsyncThrowingStream.makeStream(of: GenerationEvent.self)
        let task = Task { await self.run(prompt, options, out) }
        out.onTermination = { _ in task.cancel() }
        return stream
    }

    public func cancel() { generation += 1 }

    public nonisolated var status: AsyncStream<ModelStatus> {
        AsyncStream { continuation in
            let id = UUID()
            Task { await self.observe(id, continuation) }
            continuation.onTermination = { _ in Task { await self.stopObserving(id) } }
        }
    }

    /// Holds the model gate for the whole reply, so the voice and the embedder never run MLX alongside it.
    private func run(_ prompt: PromptPackage, _ options: GenerationOptions,
                     _ out: AsyncThrowingStream<GenerationEvent, Error>.Continuation) async {
        await ModelGate.shared.acquire()
        await generateReply(prompt, options, out)
        await ModelGate.shared.release()
    }

    private func generateReply(_ prompt: PromptPackage, _ options: GenerationOptions,
                               _ out: AsyncThrowingStream<GenerationEvent, Error>.Continuation) async {
        generation += 1
        let mine = generation
        func stillWanted() -> Bool { generation == mine && !Task.isCancelled }
        do {
            let model = try await loaded()
            guard stillWanted() else { out.yield(.finished(.cancelled)); out.finish(); return }
            set(.busy)
            defer { if current == .busy { set(.ready) } }

            var parameters = GenerateParameters()
            parameters.maxTokens = options.maxTokens
            parameters.temperature = Float(options.temperature)
            // Qwen's recommended settings for direct answers; curbs the "Canada… wait… no" loops.
            parameters.topP = Float(options.topP)
            parameters.topK = options.topK
            parameters.presencePenalty = options.presencePenalty > 0 ? Float(options.presencePenalty) : nil
            let session = ChatSession(model, instructions: prompt.system, generateParameters: parameters,
                                      additionalContext: ["enable_thinking": false])   // Qwen: answer directly
            let messages = prompt.messages.map { m -> Chat.Message in
                m.role == .assistant ? .assistant(m.text) : .user(m.text)
            }

            Memory.peakMemory = 0   // reset, so the stat is this reply's peak
            var text = ""
            var reason = FinishReason.completed
            loop: for try await event in session.streamDetails(to: messages) {
                guard stillWanted() else { reason = .cancelled; break loop }
                switch event {
                case .chunk(let chunk):
                    let before = text
                    text += chunk
                    if let stop = options.stopSequences.first(where: { text.contains($0) }) {
                        let head = String(text[..<text.range(of: stop)!.lowerBound])
                        if head.count > before.count { out.yield(.token(String(head.dropFirst(before.count)))) }
                        reason = .stopSequence
                        break loop
                    }
                    out.yield(.token(chunk))
                case .info(let info):
                    out.yield(.stats(GenerationStats(
                        promptTokens: info.promptTokenCount, generatedTokens: info.generationTokenCount,
                        promptSeconds: info.promptTime, generateSeconds: info.generateTime,
                        peakMemoryBytes: Memory.peakMemory)))
                    if info.generationTokenCount >= options.maxTokens { reason = .maxTokens }
                default:
                    break   // reasoning and tool calls aren't used by Milo
                }
            }
            out.yield(.finished(reason))
            out.finish()
        } catch is CancellationError {
            out.yield(.finished(.cancelled)); out.finish()
        } catch {
            out.finish(throwing: error)
        }
    }

    // MARK: Status

    private func set(_ s: ModelStatus) {
        current = s
        for c in observers.values { c.yield(s) }
    }
    private func observe(_ id: UUID, _ c: AsyncStream<ModelStatus>.Continuation) {
        observers[id] = c
        c.yield(current)
    }
    private func stopObserving(_ id: UUID) { observers[id] = nil }
}
