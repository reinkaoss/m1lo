import AIEngine
import Foundation
import GRDB
import Testing
@testable import Milo

/// A provider the test drives by hand, so every cancellation point is deterministic.
/// Events sent before the chat has asked for a reply are held and delivered when it does.
final class ScriptedProvider: LocalModelProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<GenerationEvent, Error>.Continuation?
    private var queued: [Result<GenerationEvent?, Error>] = []   // nil event = finish
    private(set) var prompts: [PromptPackage] = []
    private(set) var cancelCalls = 0
    private(set) var terminated = 0

    func generate(prompt: PromptPackage, options: GenerationOptions) -> AsyncThrowingStream<GenerationEvent, Error> {
        let (stream, c) = AsyncThrowingStream.makeStream(of: GenerationEvent.self)
        c.onTermination = { [weak self] _ in self?.lock.withLock { self?.terminated += 1 } }
        let backlog: [Result<GenerationEvent?, Error>] = lock.withLock {
            continuation = c; prompts.append(prompt)
            defer { queued = [] }
            return queued
        }
        for item in backlog { deliver(item) }
        return stream
    }
    func cancel() async { lock.withLock { cancelCalls += 1 } }
    var status: AsyncStream<ModelStatus> { AsyncStream { $0.yield(.ready) } }

    private func deliver(_ item: Result<GenerationEvent?, Error>) {
        let c: AsyncThrowingStream<GenerationEvent, Error>.Continuation? = lock.withLock {
            guard let c = continuation else { queued.append(item); return nil }
            if case .success(nil) = item { continuation = nil }
            if case .failure = item { continuation = nil }
            return c
        }
        guard let c else { return }
        switch item {
        case .success(let e?): c.yield(e)
        case .success(nil): c.finish()
        case .failure(let e): c.finish(throwing: e)
        }
    }

    func token(_ t: String) { deliver(.success(.token(t))) }
    func finish(_ r: FinishReason = .completed) { deliver(.success(.finished(r))); deliver(.success(nil)) }
    func fail(_ message: String) { deliver(.failure(MockModelError(message: message))) }
}

/// Lets queued main-actor work (stream delivery) run.
@MainActor private func settle() async {
    for _ in 0..<20 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(20))
    for _ in 0..<20 { await Task.yield() }
}

@MainActor
struct ChatTests {
    let db: AppDatabase
    let provider = ScriptedProvider()
    let chat: ChatStore

    init() throws {
        db = try AppDatabase.inMemory()
        chat = ChatStore(db: db, provider: provider)
    }

    private func stored() throws -> [ChatMessage] { try db.messages(in: #require(chat.conversation).id) }

    @Test func fullReplyIsSaved() async throws {
        chat.send("  Hello Milo  "); await settle()
        #expect(chat.phase == .waiting)
        #expect(chat.expression == .thinking)
        provider.token("Hi "); await settle()
        #expect(chat.phase == .streaming)
        #expect(chat.expression == .talking)
        provider.token("there!"); provider.finish()
        await chat.waitUntilIdle()

        #expect(chat.phase == .idle && chat.expression == .idle)
        let saved = try stored()
        #expect(saved.map(\.text) == ["Hello Milo", "Hi there!"])
        #expect(saved.map(\.state) == [.complete, .complete])
        #expect(saved == chat.messages)
        #expect(chat.conversation?.title == "Hello Milo")
        #expect(provider.prompts.first?.messages.map(\.text) == ["Hello Milo"])
    }

    @Test func stopBeforeFirstTokenLeavesOnlyTheQuestion() async throws {
        // Stop the instant the turn begins, before the model is even asked...
        chat.send("Hello")
        chat.stop()
        await chat.waitUntilIdle()
        #expect(chat.phase == .idle)
        #expect(try stored().map(\.role) == [.user])
        #expect(chat.messages.map(\.role) == [.user])
        #expect(provider.prompts.isEmpty)

        // ...and once the model is thinking but hasn't produced a word.
        chat.send("Hello again"); await settle()
        #expect(provider.prompts.count == 1)
        chat.stop()
        await chat.waitUntilIdle()
        #expect(chat.messages.map(\.role) == [.user, .user])
        #expect(provider.terminated == 1)   // the model was told to stop
    }

    @Test func stopMidStreamKeepsWhatArrived() async throws {
        chat.send("Hello"); await settle()
        provider.token("Half a "); provider.token("thought"); await settle()
        chat.stop()
        await chat.waitUntilIdle()
        provider.token(" that arrives too late")   // must be ignored
        await settle()
        let reply = try #require(try stored().last)
        #expect(reply.text == "Half a thought")
        #expect(reply.state == .stopped)
        #expect(chat.messages.last == reply)
        #expect(chat.canRetry)
    }

    @Test func stopAfterCompletionDoesNothing() async throws {
        chat.send("Hello"); await settle(); provider.token("Done."); provider.finish()
        await chat.waitUntilIdle()
        let before = try stored()
        chat.stop()
        await chat.waitUntilIdle()
        #expect(try stored() == before)
        #expect(provider.cancelCalls == 0)
    }

    @Test func modelCancellingCountsAsStopped() async throws {
        chat.send("Hello"); await settle(); provider.token("Partial"); provider.finish(.cancelled)
        await chat.waitUntilIdle()
        #expect(try stored().last?.state == .stopped)
    }

    @Test func failureThenRetry() async throws {
        chat.send("Hello"); await settle(); provider.token("Oops"); provider.fail("Model ran out of memory")
        await chat.waitUntilIdle()
        var reply = try #require(try stored().last)
        #expect(reply.state == .failed && reply.errorText == "Model ran out of memory")
        #expect(chat.expression == .sad)

        chat.retry(); await settle()
        provider.token("Better now."); provider.finish()
        await chat.waitUntilIdle()
        let all = try stored()
        reply = try #require(all.last)
        #expect(all.count == 2)
        #expect(reply.text == "Better now." && reply.state == .complete)
        #expect(provider.prompts.last?.messages.map(\.text) == ["Hello"])   // the failed reply isn't in the prompt
    }

    @Test func cannotSendWhileReplying() async throws {
        chat.send("One")
        chat.send("Two")
        await settle()
        #expect(chat.messages.filter { $0.role == .user }.count == 1)
        provider.finish(); await chat.waitUntilIdle()
    }

    @Test func switchingConversationMidReplyStopsIt() async throws {
        chat.send("First chat"); await settle(); provider.token("Streaming…"); await settle()
        let first = try #require(chat.conversation).id
        chat.startNewConversation()
        #expect(chat.phase == .idle && chat.messages.isEmpty)
        #expect(try db.messages(in: first).last?.state == .stopped)
        // A new chat can start straight away, and the old stream can't disturb it.
        chat.send("Second chat")
        #expect(chat.phase == .waiting)
        await settle()
        #expect(chat.phase == .waiting)
        provider.finish(); await chat.waitUntilIdle()
    }

    @Test func forceQuitMidStreamIsRepairedOnLaunch() async throws {
        chat.send("Hello"); await settle(); provider.token("Partial "); provider.token("reply"); await settle()
        // Simulate the save that would have happened, then the process dying.
        try db.updateMessage(try #require(chat.messages.last).id, text: "Partial reply", state: .streaming)
        let convo = try #require(chat.conversation).id
        _ = try db.appendMessage(to: convo, role: .assistant, text: "", state: .streaming)   // a second, empty one

        let relaunched = ChatStore(db: db, provider: ScriptedProvider())
        #expect(relaunched.messages.map(\.state) == [.complete, .interrupted])
        #expect(relaunched.messages.last?.text == "Partial reply")
        #expect(relaunched.phase == .idle && relaunched.canRetry)
    }

    @Test func aThousandMessagesLoadQuickly() throws {
        chat.seedTestMessages(1_200)
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            let fresh = ChatStore(db: db, provider: provider)
            #expect(fresh.messages.count == 1_200)
        }
        #expect(elapsed < .seconds(1))
        #expect(chat.messages.map(\.seq) == Array(0..<1_200))
    }

    @Test func deletingAConversationDeletesItsMessages() throws {
        chat.seedTestMessages(10)
        let id = try #require(chat.conversation).id
        chat.deleteConversation(id)
        #expect(chat.conversation == nil)
        #expect(try db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM message") } == 0)
    }

    @Test func titlesAreShortened() {
        #expect(ChatStore.title(from: "Short") == "Short")
        #expect(ChatStore.title(from: String(repeating: "word ", count: 20)).count <= 41)
        #expect(ChatStore.title(from: "Line one\nLine two") == "Line one")
    }
}
