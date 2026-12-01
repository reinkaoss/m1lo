import Foundation
import Testing
@testable import AIEngine

private func prompt(_ text: String) -> PromptPackage {
    PromptPackage(system: "You are Milo.", messages: [PromptMessage(role: .user, text: text)])
}

/// Collects a whole stream.
private func collect(_ s: AsyncThrowingStream<GenerationEvent, Error>) async throws -> (text: String, tokens: Int, finish: FinishReason?) {
    var text = "", tokens = 0
    var finish: FinishReason?
    for try await e in s {
        switch e {
        case .token(let t): text += t; tokens += 1
        case .finished(let r): finish = r
        case .stats: break
        }
    }
    return (text, tokens, finish)
}

struct MockModelProviderTests {
    @Test func streamsTheWholeReply() async throws {
        let m = MockModelProvider(timing: .instant)
        let r = try await collect(m.generate(prompt: prompt("hello"), options: .init()))
        #expect(r.text == MockModelProvider.reply(to: "hello"))
        #expect(r.tokens > 5)
        #expect(r.finish == .completed)
    }

    @Test func sameMessageSameReply() {
        #expect(MockModelProvider.reply(to: "Hi Milo") == MockModelProvider.reply(to: "hi milo"))
        #expect(MockModelProvider.tokens("a b\nc").joined() == "a b\nc")
    }

    @Test func respectsMaxTokens() async throws {
        let r = try await collect(MockModelProvider(timing: .instant).generate(prompt: prompt("long"), options: .init(maxTokens: 10)))
        #expect(r.tokens == 10)
        #expect(r.finish == .maxTokens)
    }

    @Test func stopsAtStopSequenceWithoutEmittingIt() async throws {
        let r = try await collect(MockModelProvider(timing: .instant).generate(prompt: prompt("long"), options: .init(stopSequences: ["Paragraph 2"])))
        #expect(r.finish == .stopSequence)
        #expect(!r.text.contains("Paragraph 2"))
        #expect(r.text.hasPrefix("Paragraph 1."))
    }

    @Test func cancelEndsTheStreamCleanly() async throws {
        let m = MockModelProvider(timing: .init(firstToken: 0...0, perToken: 0.01...0.01))
        var tokens = 0
        var finish: FinishReason?
        for try await e in m.generate(prompt: prompt("long"), options: .init()) {
            switch e {
            case .token: tokens += 1; if tokens == 5 { await m.cancel() }
            case .finished(let r): finish = r
            case .stats: break
            }
        }
        #expect(finish == .cancelled)
        #expect(tokens >= 5 && tokens < 20)
    }

    @Test func cancelBeforeTheFirstToken() async throws {
        let m = MockModelProvider(timing: .init(firstToken: 0.3...0.3, perToken: 0...0))
        let stream = m.generate(prompt: prompt("hello"), options: .init())
        Task { try? await Task.sleep(for: .milliseconds(50)); await m.cancel() }
        let r = try await collect(stream)
        #expect(r.tokens == 0)
        #expect(r.finish == .cancelled)
    }

    @Test func abandoningTheStreamStopsTheModel() async throws {
        let m = MockModelProvider(timing: .init(firstToken: 0...0, perToken: 0.01...0.01))
        let consumer = Task {
            var n = 0
            for try await e in m.generate(prompt: prompt("long"), options: .init()) { if case .token = e { n += 1 } }
            return n
        }
        try await Task.sleep(for: .milliseconds(60))
        consumer.cancel()
        _ = try? await consumer.value
        // The model goes back to ready once the producer notices.
        var iterator = m.status.makeAsyncIterator()
        var latest = await iterator.next()
        for _ in 0..<50 where latest != .ready {
            try await Task.sleep(for: .milliseconds(10))
            latest = await m.status.first { _ in true }
        }
        #expect(latest == .ready)
    }

    @Test func failureIsThrown() async {
        await #expect(throws: MockModelError.self) {
            _ = try await collect(MockModelProvider(timing: .instant).generate(prompt: prompt("please fail"), options: .init()))
        }
    }

    @Test func statusGoesBusyThenReady() async throws {
        let m = MockModelProvider(timing: .init(firstToken: 0.05...0.05, perToken: 0...0))
        var seen: [ModelStatus] = []
        let watcher = Task {
            var out: [ModelStatus] = []
            for await s in m.status { out.append(s); if out.count == 3 { break } }
            return out
        }
        try await Task.sleep(for: .milliseconds(20))
        _ = try await collect(m.generate(prompt: prompt("hello"), options: .init()))
        seen = await watcher.value
        #expect(seen == [.ready, .busy, .ready])
    }
}
