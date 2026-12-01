import AIEngine
import Foundation
import Testing
@testable import Milo

@MainActor private func settle() async {
    for _ in 0..<20 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(20))
    for _ in 0..<20 { await Task.yield() }
}
private func testDefaults() -> UserDefaults { UserDefaults(suiteName: "milo-mem-\(UUID().uuidString)")! }

struct MemoryParsingTests {
    @Test func explicitRequests() {
        #expect(MemoryExtractor.explicitRequest("Remember that my sister is called Ana.") == "My sister is called Ana")
        #expect(MemoryExtractor.explicitRequest("please remember I'm allergic to peanuts") == "I'm allergic to peanuts")
        #expect(MemoryExtractor.explicitRequest("Don't forget: dentist is Dr Shah") == "Dentist is Dr Shah")
        #expect(MemoryExtractor.explicitRequest("Do you remember my sister?") == nil)
        #expect(MemoryExtractor.explicitRequest("I can't remember where I left my keys") == nil)
    }

    @Test func validModelOutputIsAccepted() {
        let out = #"Sure! {"memories": [{"text": "The user's sister is called Ana", "category": "person"}, {"text": "The user loves climbing", "category": "Preference"}]}"#
        #expect(MemoryExtractor.parse(out) == [
            .init(text: "The user's sister is called Ana", category: .person),
            .init(text: "The user loves climbing", category: .preference),
        ])
    }

    @Test func malformedOutputIsDroppedSilently() {
        for bad in ["", "no json here", #"{"memories": "lots"}"#, #"{"memories": [{"text": "x", "category": "fact"}]}"#,
                    #"{"memories": [{"text": "The user asked the assistant a question", "category": "fact"}]}"#,
                    #"{"memories": [{"text": "The user likes tea", "category": "feelings"}]}"#,
                    #"{"memories": [{"text": "Is the user tired?", "category": "fact"}]}"#, "{{{{"] {
            #expect(MemoryExtractor.parse(bad).isEmpty, "accepted: \(bad)")
        }
        let tooMany = #"{"memories": ["# + (1...6).map { #"{"text": "The user has hobby number \#($0)", "category": "fact"}"# }.joined(separator: ",") + "]}"
        #expect(MemoryExtractor.parse(tooMany).count == 3)
    }

    @Test func duplicatesAndTriggers() {
        #expect(MemoryExtractor.isDuplicate("The user's sister is called Ana", of: ["Sister is called Ana"]))
        #expect(!MemoryExtractor.isDuplicate("The user's brother is called Tom", of: ["Sister is called Ana"]))
        #expect(MemoryExtractor.worthExtracting("I just started learning the guitar with my brother"))
        #expect(!MemoryExtractor.worthExtracting("hello"))
        #expect(!MemoryExtractor.worthExtracting("What is the capital of France then?"))
    }

    @Test func ftsQueryIsSafe() {
        #expect(AppDatabase.ftsQuery("the and of") == nil)
        #expect(AppDatabase.ftsQuery(#"what's my "sister" called? (OR NEAR"#) == #""sister"* OR "called"* OR "near""#)
    }
}

@MainActor
struct MemoryStoreTests {
    let db: AppDatabase
    let store: MemoryStore

    init() throws {
        db = try AppDatabase.inMemory()
        store = MemoryStore(db: db, provider: MockModelProvider(timing: .instant), defaults: testDefaults())
    }

    @Test func rememberSurvivesRestartAndIsRecalled() async throws {
        let app = AppModel(db: db, defaults: testDefaults(), notifications: FakeNotifications(), safetyDirectory: nil)
        app.chat.send("Remember that my sister is called Ana")
        await app.chat.waitUntilIdle()
        let reply = try #require(app.chat.messages.last)
        #expect(reply.text.contains("I'll remember"))
        #expect(reply.context?.memoryIDs.count == 1)

        // "Restart": a fresh app on the same database, with a provider we can inspect.
        let provider = ScriptedProvider()
        let relaunched = AppModel(db: db, models: ModelController(library: nil, practice: provider, defaults: testDefaults()),
                                  defaults: testDefaults(), notifications: FakeNotifications(), safetyDirectory: nil)
        relaunched.chat.startNewConversation()
        relaunched.chat.send("What's my sister called?")
        await settle()
        let prompt = try #require(provider.prompts.last)
        #expect(prompt.system.contains("My sister is called Ana"))
        provider.token("Ana!"); provider.finish()
        await relaunched.chat.waitUntilIdle()
        #expect(relaunched.chat.messages.last?.context?.memoryIDs == reply.context?.memoryIDs)
    }

    @Test func sayingItTwiceDoesNotDuplicate() {
        _ = store.intercept("Remember that I hate coriander")
        let again = store.intercept("remember I hate coriander")
        #expect(again?.reply.contains("already") == true)
        #expect(store.active.count == 1)
        #expect(store.active[0].category == .preference)
    }

    @Test func deletedMemoriesAreGoneFromSearchAndPrompts() {
        let m = store.add("My dog is called Biscuit", category: .fact)!
        #expect(store.promptAddition(for: "how is my dog?").system.contains("Biscuit"))
        store.delete(m)
        #expect(store.search("Biscuit").isEmpty)
        #expect(store.promptAddition(for: "how is my dog?").system.isEmpty)
        #expect(store.memories(ids: [m.id]).isEmpty)
    }

    @Test func editingUpdatesTheSearchIndex() {
        var m = store.add("My favourite colour is green", category: .preference)!
        m.text = "My favourite colour is purple"
        store.update(m)
        #expect(store.search("green").isEmpty)
        #expect(store.search("purple").map(\.id) == [m.id])
    }

    @Test func irrelevantMemoriesAreNotInjected() {
        let topics = ["guitar", "cycling", "paella", "Lisbon", "chess", "jazz", "sourdough", "marathon", "pottery", "astronomy",
                      "gardening", "photography", "surfing", "knitting", "origami", "kayaking", "sushi", "ballet", "poetry", "bonsai"]
        for i in 0..<240 { store.add("Fact \(i) about \(topics[i % topics.count]) and weekend plan \(i)", category: .fact) }
        let dog = store.add("My dog Biscuit is a beagle", category: .fact)!
        let recalled = store.recall(for: "Should I take Biscuit to the vet?")
        #expect(recalled.map(\.id) == [dog.id])
        #expect(store.recall(for: "Hello there, how are you?").isEmpty)
        #expect(store.recall(for: "any tips for chess and jazz and sushi and surfing and poetry?").count <= MemoryStore.maxRecalled)
    }

    /// The bug from the phone: "User name is Victor" was saved, yet "what's my name?" got "I'm Milo".
    @Test func withFewMemoriesTheyAreAllInMindFramedAsFactsAboutTheUser() {
        store.add("User name is Victor", category: .person)
        store.add("Likes strong coffee", category: .preference)
        for q in ["What's my name?", "whats my name", "Who am I?", "hey"] {
            #expect(store.recall(for: q).count == 2, "\(q)")
        }
        let prompt = store.promptAddition(for: "What's my name?").system
        #expect(prompt.contains("User name is Victor") && prompt.contains("asks their own name"))
    }

    @Test func pinnedMemoriesAreAlwaysInMind() {
        for i in 0..<20 { store.add("Fact \(i) about pottery weekend \(i)", category: .fact) }   // more than "include all"
        let pinned = store.add("Call me Vic", category: .fact)!
        store.togglePin(pinned)
        #expect(store.recall(for: "Hello there").map(\.id) == [pinned.id])
    }

    @Test func deleteAllForgetsEverything() {
        for i in 0..<10 { store.add("Memory number \(i) about cheese", category: .fact) }
        store.deleteAll()
        #expect(store.all.isEmpty)
        #expect(store.search("cheese").isEmpty)
    }

    @Test func suggestionsComeFromTheModelAndNeedApproval() async throws {
        let provider = ScriptedProvider()
        let s = MemoryStore(db: db, provider: provider, defaults: testDefaults())
        s.suggest(from: "I just started learning the guitar with my brother Tom", messageID: nil)
        await settle()
        #expect(provider.prompts.last?.system.contains("JSON") == true)
        provider.token(#"{"memories": [{"text": "The user is learning the guitar", "category": "goal"},"#)
        provider.token(#" {"text": "The user's brother is called Tom", "category": "person"}]}"#)
        provider.finish()
        await s.waitForSuggestions()
        #expect(s.suggestions.map(\.text).sorted() == ["The user is learning the guitar", "The user's brother is called Tom"])
        #expect(s.active.isEmpty)
        #expect(s.promptAddition(for: "guitar").system.isEmpty)   // not used until approved

        s.approve(s.suggestions.first { $0.text.contains("guitar") }!)
        #expect(s.promptAddition(for: "how's the guitar going?").system.contains("guitar"))
    }

    @Test func extractionFailuresAreSilent() async {
        let provider = ScriptedProvider()
        let s = MemoryStore(db: db, provider: provider, defaults: testDefaults())
        s.suggest(from: "I just started learning the guitar with my brother Tom", messageID: nil)
        await settle()
        provider.fail("model crashed")
        await s.waitForSuggestions()
        #expect(s.all.isEmpty && s.problem == nil)

        s.suggest(from: "I just started learning the guitar with my brother Tom", messageID: nil)
        await settle()
        provider.token("I'm sorry, I can't produce JSON today."); provider.finish()
        await s.waitForSuggestions()
        #expect(s.all.isEmpty && s.problem == nil)
    }

    @Test func turnedOffMeansNoSuggestions() async {
        let provider = ScriptedProvider()
        let s = MemoryStore(db: db, provider: provider, defaults: testDefaults())
        s.autoSuggest = false
        s.suggest(from: "I just started learning the guitar with my brother Tom", messageID: nil)
        await settle()
        #expect(provider.prompts.isEmpty)
    }

    @Test func aNewMessageCancelsExtraction() async throws {
        let provider = ScriptedProvider()
        let app = AppModel(db: db, models: ModelController(library: nil, practice: provider, defaults: testDefaults()),
                           defaults: testDefaults(), notifications: FakeNotifications(), safetyDirectory: nil)
        app.chat.send("I just started learning the guitar with my brother Tom"); await settle()
        provider.token("Lovely!"); provider.finish()
        await app.chat.waitUntilIdle(); await settle()
        #expect(provider.prompts.count == 2)              // the reply, then the extraction
        app.chat.send("Anyway, what's for tea?"); await settle()
        #expect(provider.prompts.count == 3)              // extraction was abandoned for the new turn
        await app.memory.waitForSuggestions()
        #expect(app.memory.all.isEmpty)
        provider.finish(); await app.chat.waitUntilIdle()
    }
}
