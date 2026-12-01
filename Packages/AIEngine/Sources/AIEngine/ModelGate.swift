import Foundation

/// One model on the graphics chip at a time.
///
/// MLX isn't safe to use from two places at once, and Milo has several MLX users: the language model,
/// the Kokoro voice and the search embedder. Each holds this gate while it runs; the others wait their turn,
/// in the order they asked.
public actor ModelGate {
    public static let shared = ModelGate()

    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    public func release() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }   // hand straight to the next in line
    }

    /// Runs `work` with the gate held.
    public nonisolated func run<T: Sendable>(_ work: @Sendable () async throws -> T) async rethrows -> T {
        await acquire()
        do {
            let result = try await work()
            await release()
            return result
        } catch {
            await release()
            throw error
        }
    }
}
