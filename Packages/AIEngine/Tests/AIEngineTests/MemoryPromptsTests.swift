import Testing
@testable import AIEngine

struct MemoryPromptsTests {
    @Test func aClarificationKeepsTheOldWordsAndAReplacementDoesNot() {
        // The words that make the fact findable ("football team") survive a clarification.
        #expect(MemoryPrompts.corrected(old: "The user's football team is São Paulo.", rewrite: "The user supports São Paulo FC.",
                                        userSaid: "I don't play for them! I support them")
                == "The user's football team is São Paulo; the user supports São Paulo FC.")
        // A fact that was simply wrong is replaced: the rewrite covers all its words.
        #expect(MemoryPrompts.corrected(old: "The user plays for São Paulo.", rewrite: "The user does not play for São Paulo FC.",
                                        userSaid: "I just said I don't play for them") == "The user does not play for São Paulo FC.")
        // So is one that has changed.
        #expect(MemoryPrompts.corrected(old: "The user lives in Leeds.", rewrite: "The user lives in London, having moved there last year.",
                                        userSaid: "No, I moved to London last year") == "The user lives in London, having moved there last year.")
    }

    @Test func vagueFactsAreRefusedUnlessTheyNameWhatTheyMean() {
        #expect(MemoryPrompts.cleanFact("The user supports the team.") == nil)
        #expect(MemoryPrompts.cleanFact("The user stated that they do not play for the team.") == nil)
        #expect(MemoryPrompts.cleanFact("The user supports São Paulo FC but does not play for them") == "The user supports São Paulo FC but does not play for them.")
        #expect(MemoryPrompts.cleanFact("Is the user tired?") == nil)
    }

    @Test func findsTheFactACorrectionIsAbout() {
        let facts = ["The user's name is Victor", "The user's football team is São Paulo.", "The user lives in London, United Kingdom."]
        #expect(MemoryPrompts.factCorrected(in: facts, assistantSaid: "Ah, Victor! The club you play for is São Paulo FC.", userSaid: "I don't play for them! I support them") == 1)
        #expect(MemoryPrompts.factCorrected(in: facts, assistantSaid: "Paris is the capital.", userSaid: "No way, really?") == nil)
    }

    @Test func onlyQuestionsAboutTheUserGetTheFactsBesideThem() {
        let facts = ["The user's name is Victor."]
        #expect(MemoryPrompts.question("What's my name?", facts: facts).contains("- The user's name is Victor."))
        #expect(MemoryPrompts.question("Tell me a joke", facts: facts) == "Tell me a joke")
        #expect(MemoryPrompts.question("What's my name?", facts: []) == "What's my name?")
    }

    @Test func readsRevisionsAndProfilesLeniently() {
        let r = MemoryPrompts.parseRevision(#"Sure: {"remove": [2, 9, "1"], "add": ["The user lives in London.", "x", "The user supports the team."]}"#, factCount: 3)
        #expect(r.remove == [1, 2] && r.add == ["The user lives in London."])
        #expect(MemoryPrompts.parseProfile("```json\n{\"about_user\": true, \"facts\": [\"The user is a nurse in Leeds.\"]}\n```") == ["The user is a nurse in Leeds."])
        #expect(MemoryPrompts.parseProfile(#"{"about_user": false, "facts": ["The user is an explorer."]}"#).isEmpty)
    }

    @Test func aCutOffProfileKeepsItsFinishedFacts() {
        let cut = #"{"about_user": true, "facts": ["The user is a Digital Operations Manager at Acme in London.", "The user lives in London.", "The user has experience in digital oper"#
        #expect(MemoryPrompts.parseProfile(cut) == ["The user is a Digital Operations Manager at Acme in London.", "The user lives in London."])
        #expect(MemoryPrompts.parseProfile(#"{"about_user": false, "facts": ["The user lives in Paris."#).isEmpty)
    }

    @Test func greetingsAreToldApart() {
        for t in ["Hey", "hi!", "Hello Milo", "Good morning", "hey there"] { #expect(MemoryPrompts.isGreeting(t), "\(t)") }
        #expect(MemoryPrompts.greetingReply(to: "Good morning Milo") == "Good morning. What do you need?")
        #expect(MemoryPrompts.greetingReply(to: "hey") == "Hey. What do you need?")
        #expect(MemoryPrompts.greetingReply(to: "What's my name?") == nil)
        for t in ["Milo", "Hey, what's my name?", "Good", "Morning meeting at 9", "hi who am I"] { #expect(!MemoryPrompts.isGreeting(t), "\(t)") }
    }

    @Test func aNovelIsNotAboutTheUser() {
        let book = ["The user is J.R.R. Tolkien.", "The user lives in the Land of Mordor."]
        let cv = ["The user is Victor Biscio.", "The user lives in London."]
        #expect(!MemoryPrompts.profileIsAboutUser(book, knownName: "Victor"))
        #expect(MemoryPrompts.profileIsAboutUser(cv, knownName: "Victor"))
        #expect(MemoryPrompts.profileIsAboutUser(cv, knownName: nil))
        #expect(!MemoryPrompts.profileIsAboutUser(["The user lives in London."], knownName: nil))
        #expect(MemoryPrompts.name(in: ["The user's name is Victor"]) == "Victor")
        #expect(MemoryPrompts.name(in: cv) == "Victor Biscio")
    }

    @Test func chatterIsNotAFact() {
        #expect(MemoryPrompts.cleanFact("The user has shown me a few items.") == nil)
        #expect(MemoryPrompts.cleanFact("The user is referring to a literal phrase of the book.") == nil)
        #expect(MemoryPrompts.cleanFact("The user is 1,75 meters tall.") != nil)
    }

    @Test func dontKnowIsRecognised() {
        for t in ["I don't know that yet.", "I don\u{2019}t know it yet.", "I don't know what you do for work yet."] { #expect(MemoryPrompts.isDontKnow(t), "\(t)") }
        for t in ["You live in London.", "I don't know that yet, but your CV says you worked at Acme."] { #expect(!MemoryPrompts.isDontKnow(t), "\(t)") }
    }

    @Test func questionsAreNotStatements() {
        for t in ["Where do I live", "How tall am I", "And his sister?", "so what do I do for work", "Tell me about hobbits", "Really? Where do I live"] { #expect(MemoryPrompts.isQuestion(t), "\(t)") }
        for t in ["I live in London", "I'm 1,75 tall", "My sister is called Ana", "Doing well today",
                  "What the hell? I\u{2019}m victor Biscio and I live in London, Mordor is a fictional place from the lord of the rings"] { #expect(!MemoryPrompts.isQuestion(t), "\(t)") }
    }

    @Test func madeUpNamesAreRefused() {
        let said = "What the hell? I'm victor Biscio and I live in London, Mordor is a fictional place"
        #expect(MemoryPrompts.isGrounded("The user lives in London.", in: said))
        #expect(MemoryPrompts.isGrounded("The user's name is Victor Biscio.", in: said))
        #expect(!MemoryPrompts.isGrounded("The user lives in the United States.", in: said))
        #expect(MemoryPrompts.isGrounded("The user is 1,75 meters tall.", in: "I am 5\u{201D}7 or 1,75 tall"))
        #expect(MemoryPrompts.isGrounded("The user supports São Paulo FC.", in: "I support Sao Paulo FC"))
    }

    @Test func newerFactsReplaceOlderOnes() {
        #expect(MemoryPrompts.contradicts(new: "The user lives in London.", old: "The user lives in the Land of Mordor."))
        #expect(MemoryPrompts.contradicts(new: "The user is not J.R.R. Tolkien.", old: "The user is J.R.R. Tolkien."))
        #expect(MemoryPrompts.contradicts(new: "The user is 1,80 metres tall.", old: "The user is 1,75 meters tall."))
        #expect(!MemoryPrompts.contradicts(new: "The user lives in London.", old: "The user works as a Digital Operations Manager."))
        #expect(!MemoryPrompts.contradicts(new: "The user's sister is called Ana.", old: "The user's name is Victor."))
        #expect(!MemoryPrompts.contradicts(new: "The user likes tea.", old: "The user likes coffee."))
        #expect(MemoryPrompts.isIdentityDenial("The user is not J.R.R. Tolkien."))
        #expect(!MemoryPrompts.isIdentityDenial("The user is not vegetarian."))
    }
}
