import Foundation

/// The wording Milo uses to keep and use facts about the user. It lives here, away from the app, so the
/// same text can be run against the real model in tests on the Mac.
public enum MemoryPrompts {
    /// How saved facts are put in front of the model.
    public static func facts(_ list: [String]) -> String {
        guard !list.isEmpty else { return "" }
        return "What you know about the user. These are true; rely on them when they are relevant, word for word, and don't add to them:\n"
            + list.map { "- \($0)" }.joined(separator: "\n")
    }

    /// Is the user asking about themselves ("what's my…", "do I…", "where am I from")?
    public static func isAboutTheUser(_ text: String) -> Bool {
        text.lowercased().range(of: #"\b(my|mine|myself|about me|know me|am i|do i|did i|have i|was i|i'm|i am|i've|should i|will i|where i|what i|who i)\b"#,
                                options: .regularExpression) != nil
    }

    /// Just a hello ("hey", "good morning Milo"), with nothing asked. The facts are left out for these: shown
    /// them, the model answers a greeting by reciting what it knows about the user (measured on the 4B model).
    public static func isGreeting(_ text: String) -> Bool {
        let words = text.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init)
        let hello: Set<String> = ["hey", "hi", "hello", "hiya", "yo", "morning", "afternoon", "evening", "good", "there", "milo", "heya", "howdy"]
        return !words.isEmpty && words.count <= 4 && words.allSatisfy(hello.contains) && words.contains { $0 != "milo" && $0 != "good" && $0 != "there" }
    }

    /// Milo's answer to a plain hello, given without the model: both models tested answer a bare greeting oddly
    /// now and then ("I'm not actually Milo"), and this is instant.
    public static func greetingReply(to text: String) -> String? {
        guard isGreeting(text) else { return nil }
        let t = text.lowercased()
        let hello = t.contains("morning") ? "Good morning." : t.contains("afternoon") ? "Good afternoon." : t.contains("evening") ? "Good evening."
            : t.range(of: #"\b(hey|heya|yo|hiya)\b"#, options: .regularExpression) != nil ? "Hey." : "Hello."
        return hello + " What do you need?"
    }

    /// The user's question as the model sees it. For a question about the user, the saved facts are repeated
    /// right beside it, where a small model pays most attention. Measured on the real model: 42 of 44 checked
    /// answers right this way, against 38 of 44 with the facts in the system prompt alone.
    public static func question(_ text: String, facts: [String]) -> String {
        guard !facts.isEmpty, isAboutTheUser(text) else { return text }
        let list = facts.map { "- \($0)" }.joined(separator: "\n")
        return "[What you know about me:\n\(list)]\n\n\(text)\n\n(Answer from the facts above, speaking to me as \u{201C}you\u{201D}. Only if none of them covers it, say you don't know that yet.)"
    }

    // MARK: Picking facts out of a message

    public static let extractorSystem = """
        You pick out lasting facts about the user from their message, to remember for future conversations.
        Reply with JSON only, no other text, in exactly this shape:
        {"memories": [{"text": "The user ...", "category": "fact"}]}
        category is one of: fact, preference, person, goal, other.
        Write each memory in the third person, starting "The user". Each one must make sense on its own: use the real \
        names, never "them", "it" or "the team". Include only things worth remembering for weeks: names, relationships, \
        work, likes and dislikes, plans, goals. Keep to what was said: don't add or change meaning. Skip small talk, \
        questions and anything about the assistant. If there is nothing worth remembering, reply {"memories": []}.
        Example. Message: "my football team is Arsenal and I'm learning Spanish"
        {"memories": [{"text": "The user supports Arsenal (their football team).", "category": "preference"}, \
        {"text": "The user is learning Spanish.", "category": "goal"}]}
        """

    // MARK: Correcting facts

    public static let reviserSystem = """
        You keep a short numbered list of facts about the user. The user has just corrected something or asked you to \
        update your memory. Work out what should change and reply with JSON only, in exactly this shape:
        {"remove": [2], "add": ["The user ..."]}
        "remove" lists the numbers of facts that are wrong or that the new fact replaces. "add" holds at most two new \
        facts, each in the third person starting "The user", each complete on its own with real names (never "them", \
        "it" or "the team"). Only add what is new or corrected; never repeat a fact that is already listed and still \
        right. If nothing should change, reply {"remove": [], "add": []}.
        Example. Facts: 1. The user's name is Sam. 2. The user works at Tesco.
        Conversation: User: where do I work? Assistant: You work at Tesco. User: no, I left, I'm at Asda now
        {"remove": [2], "add": ["The user works at Asda (left Tesco)."]}
        Example. Facts: 1. The user's favourite band is Oasis.
        Conversation: User: what's my favourite band? Assistant: You play in Oasis. User: I don't play in it, I'm just a fan
        {"remove": [], "add": ["The user is a fan of Oasis and does not play in Oasis."]}
        """

    /// `conversation` is the last few turns, oldest first, as (speaker is the user, text).
    public static func reviserPrompt(facts: [String], conversation: [(fromUser: Bool, text: String)]) -> PromptPackage {
        let list = facts.isEmpty ? "(none yet)" : facts.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let talk = conversation.map { "\($0.fromUser ? "User" : "Assistant"): \($0.text.prefix(300))" }.joined(separator: "\n")
        return PromptPackage(system: reviserSystem, messages: [PromptMessage(role: .user, text: "Facts:\n\(list)\n\nConversation:\n\(talk)")])
    }

    public struct Revision: Equatable, Sendable {
        public var remove: [Int]   // 1-based fact numbers
        public var add: [String]
        public init(remove: [Int], add: [String]) { self.remove = remove; self.add = add }
        public var isEmpty: Bool { remove.isEmpty && add.isEmpty }
    }

    /// Reads the model's answer, dropping anything malformed, vague or out of range.
    public static func parseRevision(_ output: String, factCount: Int) -> Revision {
        guard let json = object(in: output) else { return Revision(remove: [], add: []) }
        let add = ((json["add"] as? [Any]) ?? []).compactMap { $0 as? String }.compactMap(cleanFact).prefix(2)
        var remove = ((json["remove"] as? [Any]) ?? []).compactMap { ($0 as? Int) ?? ($0 as? String).flatMap(Int.init) }
            .filter { (1...max(factCount, 1)).contains($0) && factCount > 0 }
        remove = Array(Set(remove)).sorted()
        // Removing without replacing is only trusted one fact at a time.
        if add.isEmpty, remove.count > 1 { remove = [] }
        return Revision(remove: Array(remove.prefix(3)), add: Array(add))
    }

    // MARK: Correcting one fact

    public static let rewriteSystem = """
        You correct one saved fact about the user, using what the user just said. Reply with the corrected fact only, \
        in the third person, starting "The user", using the real names (never "them" or "it").
        - If the saved fact is still true and the user is only clearing up a misunderstanding, repeat the saved fact \
        word for word, then add the clarification after a semicolon.
        - If the saved fact is no longer true, replace it with what is true now.
        Example 1. Saved fact: The user's favourite band is Oasis. Assistant said: You play in Oasis. User said: I don't play in it, I'm just a fan
        The user's favourite band is Oasis; the user is a fan of Oasis and does not play in Oasis.
        Example 2. Saved fact: The user works at Tesco. Assistant said: You work at Tesco. User said: no, I left, I'm at Asda now
        The user works at Asda, having left Tesco.
        """

    public static func rewritePrompt(fact: String, assistantSaid: String, userSaid: String) -> PromptPackage {
        PromptPackage(system: rewriteSystem, messages: [PromptMessage(role: .user,
            text: "Saved fact: \(fact)\nAssistant said: \(assistantSaid.prefix(240))\nUser said: \(userSaid.prefix(240))")])
    }

    /// The fact to save after a correction. The model's rewrite often drops the words that made the old fact
    /// findable ("football team"), so unless the old fact was actually replaced, the two are kept together.
    public static func corrected(old: String, rewrite: String, userSaid: String) -> String {
        if subsumes(new: rewrite, old: old, share: 0.99) { return rewrite }
        let changed = #"(?i)\b(moved|now|left|no longer|any ?more|changed|used to|instead|quit|retired|sold|broke up|divorced|spelled|spelt|it's actually|not .+ but)\b"#
        if userSaid.range(of: changed, options: .regularExpression) != nil { return rewrite }
        let first = old.trimmingCharacters(in: CharacterSet(charactersIn: " .!"))
        let second = rewrite.prefix(1).lowercased() + rewrite.dropFirst()
        let both = "\(first); \(second)"
        return both.count <= 200 ? both : rewrite
    }

    /// The saved fact a correction is about: the one sharing the most telling words with what was just said.
    /// nil when nothing shares at least two.
    public static func factCorrected(in facts: [String], assistantSaid: String, userSaid: String) -> Int? {
        let said = tellingWords(assistantSaid).union(tellingWords(userSaid))
        let scored = facts.enumerated().map { ($0.offset, tellingWords($0.element).intersection(said).count) }
        guard let best = scored.max(by: { $0.1 < $1.1 }), best.1 >= 2 else { return nil }
        return best.0
    }

    static func tellingWords(_ s: String) -> Set<String> {
        let filler: Set<String> = ["the", "user", "users", "you", "your", "are", "was", "has", "have", "and", "not", "does", "don", "for", "from", "with",
                                   "that", "this", "them", "they", "their", "what", "who", "yes", "still", "simply", "just", "said", "called", "named", "name"]
        return Set(s.lowercased().replacingOccurrences(of: "'s", with: "").split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { $0.count > 2 && !filler.contains($0) }.map(stem))
    }

    /// "lives" and "live", "played" and "play" meet.
    static func stem(_ word: String) -> String {
        var w = word
        for suffix in ["ing", "ed", "s"] where w.count - suffix.count >= 3 && w.hasSuffix(suffix) { w.removeLast(suffix.count); break }
            if w.count >= 4, w.hasSuffix("e") { w.removeLast() }   // "lives", "live" and "lived" all become "liv"
        return w
    }

    // MARK: Does a new fact replace an old one?

    public static let replacesSystem = """
        You compare two notes about the same person. Reply with one word: "yes" if the NEW note makes the OLD note \
        wrong or out of date, "no" if both can be true together.
        """

    public static func replacesPrompt(old: String, new: String) -> PromptPackage {
        PromptPackage(system: replacesSystem, messages: [PromptMessage(role: .user, text: "OLD: \(old)\nNEW: \(new)")])
    }

    public static func saysYes(_ output: String) -> Bool {
        output.lowercased().trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("yes")
    }

    /// Two facts are about the same thing if they share most of their telling words. Only then is the model
    /// asked whether one replaces the other.
    public static func sameSubject(_ a: String, _ b: String) -> Bool {
        let filler: Set<String> = ["the", "user", "users", "user's", "a", "an", "is", "are", "has", "have", "and", "of", "in", "at", "to", "as", "for",
                                   "their", "they", "not", "does", "do", "from", "with", "called", "named", "name"]
        func words(_ s: String) -> Set<String> {
            Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 && !filler.contains($0) })
        }
        let x = words(a), y = words(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        return Double(x.intersection(y).count) / Double(min(x.count, y.count)) >= 0.5
    }

    /// True when `new` covers what `old` says (so `old` can go): most of old's telling words appear in new.
    /// "The user lives in London (moved from Leeds)." covers "The user lives in Leeds."
    public static func subsumes(new: String, old: String, share: Double = 0.6) -> Bool {
        let filler: Set<String> = ["the", "user", "users", "a", "an", "is", "are", "has", "have", "and", "of", "in", "at", "to", "as", "for",
                                   "their", "they", "not", "does", "do", "from", "with", "called", "named", "name", "team", "club"]
        func stem(_ w: String) -> String {
            var w = w
            for suffix in ["ing", "ed", "s"] where w.count - suffix.count >= 3 && w.hasSuffix(suffix) { w.removeLast(suffix.count); break }
            if w.count >= 4, w.hasSuffix("e") { w.removeLast() }   // "lives", "live" and "lived" all become "liv"
            return w
        }
        func words(_ s: String) -> Set<String> {
            Set(s.lowercased().replacingOccurrences(of: "'s", with: "").split { !$0.isLetter && !$0.isNumber }.map(String.init)
                .filter { $0.count > 2 && !filler.contains($0) }.map(stem))
        }
        let o = words(old), n = words(new)
        guard !o.isEmpty, !n.isEmpty else { return false }
        return Double(o.intersection(n).count) / Double(o.count) >= share
    }

    /// How a saved fact is shown to the model. One in the user's own words ("My sister is called Ana") is marked
    /// as a quote, so "my" can't be mistaken for the assistant.
    public static func shown(_ fact: String) -> String {
        guard fact.range(of: #"(?i)\b(i|i'm|i've|my|me|mine|we|our)\b"#, options: .regularExpression) != nil,
              !fact.lowercased().hasPrefix("the user") else { return fact }
        return "The user said: \u{201C}\(fact)\u{201D}"
    }

    // MARK: Facts about the user from a document

    public static let profileSystem = """
        The text below comes from a document the user added to their own library. If it is about the user themselves \
        (their CV, profile, a letter or bill addressed to them), list the key facts about the user it states, in this \
        order: full name; current or most recent job title and employer; where they live; education; main skills; \
        languages spoken. Reply with JSON only, in exactly this shape:
        {"about_user": true, "facts": ["The user ..."]}
        Each fact is one short sentence in the third person starting "The user", using only what the text says. \
        At most eight facts. Leave out email addresses, phone numbers and street addresses. If the text is not about the \
        user (a book, an article, a manual), reply {"about_user": false, "facts": []}.
        """

    public static func profilePrompt(title: String, text: String) -> PromptPackage {
        PromptPackage(system: profileSystem, messages: [PromptMessage(role: .user, text: "Document: \(title)\n\n\(text.prefix(2600))")])
    }

    public static func parseProfile(_ output: String) -> [String] {
        if let json = object(in: output) {
            guard (json["about_user"] as? Bool) == true else { return [] }
            return Array(((json["facts"] as? [Any]) ?? []).compactMap { $0 as? String }.compactMap(cleanFact).prefix(8))
        }
        // A longer answer can be cut off before the closing brackets: keep the facts that were finished.
        guard output.range(of: #""about_user"\s*:\s*true"#, options: .regularExpression) != nil,
              let regex = try? NSRegularExpression(pattern: #""(The user[^"\\]*)""#) else { return [] }
        let found = regex.matches(in: output, range: NSRange(output.startIndex..., in: output))
            .compactMap { Range($0.range(at: 1), in: output).map { String(output[$0]) } }
        return Array(found.compactMap(cleanFact).prefix(8))
    }

    // MARK: Keeping facts honest

    /// A question rather than a statement: "Where do I live", "how tall am I?". Nothing is learned from these,
    /// because the model answers its own question when asked to pick out facts ("The user lives in the United States").
    public static func isQuestion(_ text: String) -> Bool {
        // "What the hell? I'm Victor and I live in London" says something: every sentence has to be a question.
        let sentences = text.components(separatedBy: CharacterSet(charactersIn: ".!?\n")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if sentences.count > 1 {
            var rest = Substring(text)
            return sentences.allSatisfy { sentence in
                guard let r = rest.range(of: sentence) else { return false }
                rest = rest[r.upperBound...]
                return rest.first == "?" || isSingleQuestion(sentence)
            }
        }
        return isSingleQuestion(text)
    }

    private static func isSingleQuestion(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.hasSuffix("?") { return true }
        return t.range(of: #"^(?:and |so |but |ok,? |hey,? |milo,? )*(who|what|what's|whats|where|where's|when|why|how|which|whose|do|does|did|is|are|am|was|were|can|could|would|should|will|have|has|tell me)\b"#,
                       options: .regularExpression) != nil
    }

    /// Every name and number in a learned fact must come from what the user actually said: a fact the model
    /// made up ("United States" when the user said nothing of the kind) is refused.
    public static func isGrounded(_ fact: String, in said: String) -> Bool {
        func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() }
        let source = fold(said)
        let sourceWords = Set(source.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let words = fact.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "\u{2019}" }.map(String.init).dropFirst(2)   // "The user…"
        for w in words {
            let isName = w.first?.isUppercase == true && w.count > 1
            let isNumber = w.contains { $0.isNumber }
            guard isName || isNumber else { continue }
            let bare = fold(w).replacingOccurrences(of: #"['\u{2019}]s$"#, with: "", options: .regularExpression)
            if !sourceWords.contains(bare) && !source.contains(bare) { return false }
        }
        return true
    }

    /// What a fact is about when only one answer can be true at a time: where the user lives, their name,
    /// their height. A newer fact about the same thing replaces the older one.
    public static func singleValuedTopic(_ fact: String) -> String? {
        let t = fact.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let topics: [(String, String)] = [
            ("home", #"^the user (currently )?(lives|is living|resides|is based) in\b"#),
            ("name", #"^the user's (full )?name is\b|^the user is called\b"#),
            ("height", #"^the user is [\d.,]+ ?(m|cm|metres|meters|feet|ft)\b|^the user's height\b|\btall\b"#),
            ("age", #"^the user is \d+( years old)?\.?$|^the user's age\b"#),
            ("job", #"^the user (currently )?works as\b|^the user's job\b"#),
        ]
        return topics.first { t.range(of: $0.1, options: .regularExpression) != nil }?.0
    }

    /// Should `old` go now that `new` is known? Either they answer the same single-valued question,
    /// or `new` is `old` denied ("The user is not J.R.R. Tolkien." against "The user is J.R.R. Tolkien.").
    public static func contradicts(new: String, old: String) -> Bool {
        if let a = singleValuedTopic(new), a == singleValuedTopic(old) { return true }
        func bare(_ s: String) -> String {
            s.lowercased().replacingOccurrences(of: #"\b(not|no longer|never|does not|doesn't|don't|isn't)\b ?"#, with: "", options: .regularExpression)
                .filter { $0.isLetter || $0.isNumber }
        }
        let denies = new.lowercased().range(of: #"\b(not|no longer|never|doesn't|isn't)\b"#, options: .regularExpression) != nil
        return denies && bare(new) == bare(old)
    }

    /// "The user is not J.R.R. Tolkien.": only there to undo a wrong fact. Kept, it gets mentioned out of the blue.
    public static func isIdentityDenial(_ fact: String) -> Bool {
        fact.range(of: #"^The user is not (?:[A-Z]|the author|the writer)"#, options: .regularExpression) != nil
    }

    // MARK: Whose document is it

    /// The name a set of facts gives the user: "The user is Victor Biscio." or "The user's (full) name is Victor".
    public static func name(in facts: [String]) -> String? {
        for f in facts {
            for p in [#"^The user(?:'s|\x{2019}s) (?:full )?name is ([^.,;]+)"#, #"^The user is ((?:[A-Z][\w.'\x{2019}-]*\s?){1,4})\.?$"#] {
                guard let re = try? NSRegularExpression(pattern: p), let m = re.firstMatch(in: f, range: NSRange(f.startIndex..., in: f)),
                      let r = Range(m.range(at: 1), in: f) else { continue }
                return String(f[r]).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
            }
        }
        return nil
    }

    /// Two names for the same person: they share a name of three letters or more ("Victor", "Victor Biscio").
    public static func sameName(_ a: String, _ b: String) -> Bool {
        func parts(_ s: String) -> Set<String> {
            Set(s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
                .split { !$0.isLetter }.map(String.init).filter { $0.count >= 3 })
        }
        return !parts(a).isDisjoint(with: parts(b))
    }

    /// Are these facts, read from a document, about this user? A novel's author is not the user:
    /// when the user's name is known, the document must give the same name; when it isn't, it must give one.
    public static func profileIsAboutUser(_ facts: [String], knownName: String?) -> Bool {
        guard let claimed = name(in: facts) else { return false }
        guard let known = knownName, !known.isEmpty else { return true }
        return sameName(claimed, known)
    }

    /// Passages from the user's own papers (a CV), shown for a question about the user.
    public static func personalPassages(_ block: String) -> String {
        """
        Passages from the user's own documents about themselves (for example their CV). The person they describe is \
        the user: use them to answer questions about the user, speaking to them as "you". If they don't contain the \
        answer, say you don't know that yet.

        \(block)
        """
    }

    /// A reply that only says Milo doesn't know. Left out of the history shown to the model, which otherwise
    /// copies it as the answer to the next, unrelated question.
    public static func isDontKnow(_ reply: String) -> Bool {
        reply.count < 70 && reply.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .range(of: #"^(i'm sorry, |sorry, )?(i|you) (don't|do not) know (that|it|this|what[^.]*|where[^.]*|how[^.]*|who[^.]*)?( yet)?[.!]?$"#, options: .regularExpression) != nil
    }

    // MARK: Checking

    /// A fact worth keeping: a real sentence that stands on its own. nil otherwise.
    public static func cleanFact(_ raw: String) -> String? {
        var t = raw.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.replacingOccurrences(of: "**", with: "")
        guard (8...200).contains(t.count), !t.hasSuffix("?"), !t.contains("{"), !t.lowercased().contains("assistant") else { return nil }
        // "The user supports the team." means nothing later on.
        let vague = #"(?i)\b(them|they|it|this|that|those|these|the (team|club|company|place|person|thing|document|text))\b"#
        // ...unless the sentence itself names who or what is meant ("supports São Paulo FC but does not play for them").
        let named = t.dropFirst(8).contains { $0.isUppercase || $0.isNumber }
        if !named, t.range(of: vague, options: .regularExpression) != nil { return nil }
        // "The user has shown me a few items.", "The user is referring to a phrase": about the chat, not the user.
        let chatter = #"(?i)\b(me|is referring|is asking|asked|is talking|was talking|has shown|showed|is requesting|requested|wants to know|is looking for|mentioned|is correcting|corrected)\b"#
        if t.range(of: chatter, options: .regularExpression) != nil { return nil }
        if let last = t.last, !".!".contains(last) { t += "." }
        return t
    }

    static func object(in output: String) -> [String: Any]? {
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"), start < end,
              let data = String(output[start...end]).data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
