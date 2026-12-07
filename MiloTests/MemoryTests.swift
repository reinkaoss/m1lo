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
            .init(text: "The user's sister is called Ana.", category: .person),
            .init(text: "The user loves climbing.", category: .preference),
        ])
    }

    @Test func malformedOutputIsDroppedSilently() {
        for bad in ["", "no json here", #"{"memories": "lots"}"#, #"{"memories": [{"text": "x", "category": "fact"}]}"#,
                    #"{"memories": [{"text": "The user asked the assistant a question", "category": "fact"}]}"#,
                    #"{"memories": [{"text": "The user supports the team", "category": "fact"}]}"#,   // means nothing on its own
                    #"{"memories": [{"text": "Is the user tired?", "category": "fact"}]}"#, "{{{{"] {
            #expect(MemoryExtractor.parse(bad).isEmpty, "accepted: \(bad)")
        }
        let tooMany = #"{"memories": ["# + (1...6).map { #"{"text": "The user has hobby number \#($0)", "category": "fact"}"# }.joined(separator: ",") + "]}"
        #expect(MemoryExtractor.parse(tooMany).count == 3)
        // A kind the model made up is filed under "other" rather than losing the fact.
        #expect(MemoryExtractor.parse(#"{"memories": [{"text": "The user is going to Lisbon in March", "category": "plan"}]}"#).first?.category == .other)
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

    @Test func everyMemoryIsAlwaysInMind() {
        let topics = ["guitar", "cycling", "paella", "Lisbon", "chess", "jazz", "sourdough", "marathon", "pottery", "astronomy"]
        for i in 0..<20 { store.add("The user likes \(topics[i % topics.count]) on day \(i).", category: .fact) }
        let dog = store.add("My dog Biscuit is a beagle", category: .fact)!
        for q in ["Should I take Biscuit to the vet?", "Hello there, how are you?", "hey"] {
            #expect(store.recall(for: q).count == 21, "\(q)")
        }
        #expect(store.recall().last?.id == dog.id)   // oldest first
    }

    @Test func pastTheSizeLimitTheLeastRecentlyChangedGoFirst() {
        for i in 0..<80 { store.add("The user once visited town number \(i) on a long cycling holiday.", category: .fact) }
        let kept = store.recall()
        #expect(kept.count < 80 && kept.map { $0.text.count + 3 }.reduce(0, +) <= MemoryStore.maxRecallCharacters)
        #expect(kept.last?.text.contains("number 79") == true)
    }

    /// The bug from the phone: "User name is Victor" was saved, yet "what's my name?" got "I'm Milo".
    @Test func factsAreFramedAsWhatMiloKnowsAndRepeatedBesideAPersonalQuestion() {
        store.add("The user's name is Victor.", category: .person)
        store.add("My sister is called Ana", category: .person)
        let addition = store.promptAddition(for: "What's my name?")
        #expect(addition.system.contains("What you know about the user") && addition.system.contains("The user's name is Victor."))
        #expect(addition.system.contains("The user said: \u{201C}My sister is called Ana\u{201D}"))   // the user's own words are marked as a quote
        let asked = MemoryPrompts.question("What's my name?", facts: addition.userFacts)
        #expect(asked.contains("- The user's name is Victor.") && asked.contains("What's my name?") && asked.contains("say you don't know"))
        #expect(MemoryPrompts.question("What's the capital of France?", facts: addition.userFacts) == "What's the capital of France?")
    }

    @Test func deleteAllForgetsEverything() {
        for i in 0..<10 { store.add("Memory number \(i) about cheese", category: .fact) }
        store.deleteAll()
        #expect(store.all.isEmpty)
        #expect(store.search("cheese").isEmpty)
    }

    @Test func whatTheUserSaysAboutThemselvesIsLearnedStraightAway() async throws {
        let provider = ScriptedProvider()
        let s = MemoryStore(db: db, provider: provider, defaults: testDefaults())
        var shown: [String] = []
        s.learn(from: "I just started learning the guitar with my brother Tom", recent: [], messageID: nil) { added, _ in shown = added.map(\.text) }
        await settle()
        #expect(provider.prompts.last?.system.contains("JSON") == true)
        provider.token(#"{"memories": [{"text": "The user is learning the guitar", "category": "goal"},"#)
        provider.token(#" {"text": "The user supports the team", "category": "fact"},"#)   // means nothing on its own: dropped
        provider.token(#" {"text": "The user's brother is called Tom", "category": "person"}]}"#)
        provider.finish()
        await s.waitForSuggestions()
        #expect(s.active.map(\.text).sorted() == ["The user is learning the guitar.", "The user's brother is called Tom."])
        #expect(shown.count == 2)
        #expect(s.promptAddition(for: "anything").system.contains("guitar"))   // in mind from then on, no approval step
    }

    /// The real exchange from the phone: "I don't play for them! I support them".
    @Test func aCorrectionUpdatesTheSavedFacts() async throws {
        let provider = ScriptedProvider()
        let s = MemoryStore(db: db, provider: provider, defaults: testDefaults())
        s.add("The user's name is Victor.", category: .person)
        s.add("The user plays for São Paulo.", category: .fact)
        var change: ([String], [String]) = ([], [])
        s.learn(from: "I don't play for them! I support them",
                recent: [(true, "What's my football team?"), (false, "The club you play for is São Paulo FC."), (true, "I don't play for them! I support them")],
                messageID: nil) { added, removed in change = (added.map(\.text), removed.map(\.text)) }
        await settle()
        // The fact the correction is about is found by its words, then the model rewrites just that one.
        #expect(provider.prompts.last?.messages.last?.text.hasPrefix("Saved fact: The user plays for São Paulo.") == true)
        provider.token("The user supports São Paulo FC but does not play for them."); provider.finish()
        await s.waitForSuggestions()
        #expect(s.active.map(\.text).sorted() == ["The user supports São Paulo FC but does not play for them.", "The user's name is Victor."])
        #expect(change.0 == ["The user supports São Paulo FC but does not play for them."] && change.1 == ["The user plays for São Paulo."])
    }

    @Test func aCorrectionAboutSomethingNewIsAdded() async throws {
        let provider = ScriptedProvider()
        let s = MemoryStore(db: db, provider: provider, defaults: testDefaults())
        s.add("The user's name is Victor.", category: .person)
        s.learn(from: "No, I'm vegetarian", recent: [(true, "Suggest a dinner"), (false, "How about a steak?"), (true, "No, I'm vegetarian")], messageID: nil)
        await settle()
        #expect(provider.prompts.last?.messages.last?.text.contains("1. The user's name is Victor.") == true)
        // The model repeats a fact it was given and names one to remove: both are ignored.
        provider.token(#"{"remove": [1], "add": ["The user's name is Victor", "The user is vegetarian."]}"#); provider.finish()
        await s.waitForSuggestions()
        #expect(s.active.map(\.text).sorted() == ["The user is vegetarian.", "The user's name is Victor."])
    }

    @Test func updateYourMemorySavesWhatWasJustSaid() async throws {
        let provider = ScriptedProvider()
        let s = MemoryStore(db: db, provider: provider, defaults: testDefaults())
        s.add("The user lives in Leeds.", category: .fact)
        async let reply = s.interceptInChat("So maybe update your memory to avoid mistakes",
                                            recent: [(true, "Where do I live?"), (false, "You live in Leeds."), (true, "No, I moved to London last year"), (false, "Understood, you live in Leeds no longer."), (true, "So maybe update your memory to avoid mistakes")])
        await settle()
        provider.token("The user lives in London (moved from Leeds last year)."); provider.finish()
        let text = await reply?.reply ?? ""
        #expect(text.contains("Saved to my memory") && text.contains("London") && text.contains("replaces"))
        #expect(s.active.map(\.text) == ["The user lives in London (moved from Leeds last year)."])
    }

    @Test func rememberThatIsRewrittenInTheThirdPersonOrKeptAsSaid() async throws {
        let provider = ScriptedProvider()
        let s = MemoryStore(db: db, provider: provider, defaults: testDefaults())
        async let first = s.interceptInChat("Add this to your memory my football team is São Paulo", recent: [])
        await settle()
        provider.token(#"{"memories": [{"text": "The user's football team is São Paulo.", "category": "preference"}]}"#); provider.finish()
        #expect(await first?.reply.contains("The user's football team is São Paulo.") == true)
        async let second = s.interceptInChat("Remember that my sister is called Ana", recent: [])
        await settle()
        provider.token("Sure thing!"); provider.finish()   // no usable answer: the user's words are kept
        #expect(await second?.reply.contains("My sister is called Ana") == true)
        #expect(s.active.count == 2)
        #expect(await s.interceptInChat("What's the weather like?", recent: []) == nil)
    }

    @Test func questionsTeachNothingAndNewFactsReplaceOldOnes() async throws {
        let provider = ScriptedProvider()
        let s = MemoryStore(db: db, provider: provider, defaults: testDefaults())
        s.add("The user lives in the Land of Mordor.")
        s.learn(from: "Where do I live", recent: [], messageID: nil)
        await settle()
        #expect(provider.prompts.isEmpty)   // a question: the model isn't even asked
        var removed: [String] = []
        s.learn(from: "I'm Victor Biscio and I live in London now", recent: [], messageID: nil) { _, r in removed = r.map(\.text) }
        await settle()
        provider.token(#"{"memories": [{"text": "The user lives in London.", "category": "fact"}, {"text": "The user lives in the United States.", "category": "fact"}]}"#)
        provider.finish()
        await s.waitForSuggestions()
        #expect(s.active.map(\.text) == ["The user lives in London."])   // the made-up one refused, Mordor replaced
        #expect(removed == ["The user lives in the Land of Mordor."])
    }

    @Test func oldBadFactsAreClearedAtLaunch() async throws {
        let convo = try db.createConversation()
        _ = try db.appendMessage(to: convo.id, role: .user, text: "Where do I live", state: .complete)
        let reply = try db.appendMessage(to: convo.id, role: .assistant, text: "London.", state: .complete)
        _ = try db.appendMessage(to: convo.id, role: .user, text: "I'm Victor", state: .complete)
        let reply2 = try db.appendMessage(to: convo.id, role: .assistant, text: "Hi.", state: .complete)
        let first = MemoryStore(db: db, provider: MockModelProvider(timing: .instant), defaults: testDefaults())
        first.add("The user lives in the United States.", source: reply.id, confidence: MemoryStore.chatConfidence)
        first.add("The user's name is Victor.", source: reply2.id, confidence: MemoryStore.chatConfidence)
        first.add("The user is J.R.R. Tolkien.", confidence: MemoryStore.documentConfidence)
        first.add("The user lives in the Land of Mordor.", confidence: MemoryStore.documentConfidence)
        try await Task.sleep(for: .milliseconds(700))   // a separate document, read later
        first.add("The user is Victor Biscio.", confidence: MemoryStore.documentConfidence)
        let reopened = MemoryStore(db: db, provider: MockModelProvider(timing: .instant), defaults: testDefaults())
        #expect(reopened.active.map(\.text).sorted() == ["The user is Victor Biscio.", "The user's name is Victor."])
    }

    @Test func factsAboutTheUserComeFromTheirOwnDocuments() async throws {
        let provider = ScriptedProvider()
        let s = MemoryStore(db: db, provider: provider, defaults: testDefaults())
        async let learned = s.learnFromDocument(title: "CV", text: "Sam Carter. Nurse at St Mary's Hospital, Leeds.")
        await settle()
        #expect(provider.prompts.last?.messages.last?.text.contains("Document: CV") == true)
        provider.token("```json\n" + #"{"about_user": true, "facts": ["The user's full name is Sam Carter.", "The user works as a nurse at St Mary's Hospital."]}"# + "\n```"); provider.finish()
        #expect(await learned?.count == 2)
        async let book = s.learnFromDocument(title: "Across the Ice", text: "Chapter 1. The expedition left in March.")
        await settle()
        provider.token(#"{"about_user": false, "facts": ["The user is an explorer."]}"#); provider.finish()
        #expect(await book == nil)
        // A novel the model mistakes for a CV: the name isn't the user's, so nothing is kept.
        async let novel = s.learnFromDocument(title: "Tolkien", text: "The Lord of the Rings, by J.R.R. Tolkien.")
        await settle()
        provider.token(#"{"about_user": true, "facts": ["The user is J.R.R. Tolkien.", "The user lives in the Land of Mordor."]}"#); provider.finish()
        #expect(await novel == nil)
        #expect(s.active.count == 2)
    }

    @Test func extractionFailuresAreSilent() async {
        let provider = ScriptedProvider()
        let s = MemoryStore(db: db, provider: provider, defaults: testDefaults())
        s.learn(from: "I just started learning the guitar with my brother Tom", recent: [], messageID: nil)
        await settle()
        provider.fail("model crashed")
        await s.waitForSuggestions()
        #expect(s.all.isEmpty && s.problem == nil)

        s.learn(from: "I just started learning the guitar with my brother Tom", recent: [], messageID: nil)
        await settle()
        provider.token("I'm sorry, I can't produce JSON today."); provider.finish()
        await s.waitForSuggestions()
        #expect(s.all.isEmpty && s.problem == nil)
    }

    @Test func turnedOffMeansNothingIsLearned() async {
        let provider = ScriptedProvider()
        let s = MemoryStore(db: db, provider: provider, defaults: testDefaults())
        s.autoSuggest = false
        s.learn(from: "I just started learning the guitar with my brother Tom", recent: [], messageID: nil)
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
