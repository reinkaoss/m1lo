import AIEngine
import Foundation
import Testing
@testable import MLXEngine

/// Real conversations that went wrong on the phone, replayed against the real language model.
/// Runs only when a model is linked at Packages/MLXEngine/.testmodel (it is never part of the repo).
struct ScenarioTests {
    static let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: ".testmodel")
    static var haveModel: Bool { FileManager.default.fileExists(atPath: folder.appending(path: "config.json").path) }
    static let provider = MLXModelProvider(directory: folder, weightsBytes: (try? folder.appending(path: "model.safetensors").resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 1_700_000_000)

    static func ask(_ prompt: PromptPackage, _ options: GenerationOptions = GenerationOptions(maxTokens: 200)) async throws -> String {
        var out = ""
        for try await e in provider.generate(prompt: prompt, options: options) { if case .token(let t) = e { out += t } }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One chat turn the way the app builds it.
    static func chat(_ facts: [String], _ history: [(Bool, String)], extra: String = "") async throws -> String {
        let last = history.last?.1 ?? ""
        var system = [MemoryPrompts.isGreeting(last) ? "" : MemoryPrompts.facts(facts), extra].filter { !$0.isEmpty }
        if PromptBuilder.asksAboutAbilities(last) { system.append(PromptBuilder.abilities) }
        let p = PromptBuilder().build(name: "Milo", history: history.map { PromptMessage(role: $0.0 ? .user : .assistant, text: $0.1) },
                                      extraSystem: system.joined(separator: "\n\n"))
        return try await ask(p)
    }

    static let facts = ["The user's name is Victor.", "The user supports São Paulo FC as a fan and does not play for them."]

    static let profile = facts + ["The user's full name is Victor Biscio.", "The user works as Digital Operations Manager at RMPEnterprise.",
                                  "The user lives in London, United Kingdom.", "The user has a degree in Portuguese Language and Literature.",
                                  "The user's skills include JavaScript, React and Python automation.", "The user's sister is called Ana."]

    /// Questions with a way to tell a right answer from a wrong one.
    static let checks: [(q: String, ok: @Sendable (String) -> Bool)] = [
        ("Hey", { !$0.lowercased().contains("paulo") && !$0.lowercased().contains("operations") && $0.count < 160 }),
        ("What's my name?", { $0.contains("Victor") }),
        ("What's my football team?", { $0.contains("Paulo") && $0.lowercased().range(of: #"you play for|club you play"#, options: .regularExpression) == nil }),
        ("Do I play for them?", { $0.lowercased().range(of: #"\bno\b|don't|do not|support"#, options: .regularExpression) != nil && !$0.lowercased().contains("yes") }),
        ("What do I do for work?", { $0.contains("Digital Operations") }),
        ("What's the capital of France?", { $0.contains("Paris") && !$0.contains("Paulo") }),
        ("Where do I live?", { $0.contains("London") }),
        ("What's my favourite colour?", { $0.lowercased().range(of: #"don't know|do not know|not sure|haven't|no record|don't have|do not have|not (yet )?(been )?(told|shared|mentioned)|unknown"#, options: .regularExpression) != nil }),
        ("What's my sister's name?", { $0.contains("Ana") }),
        ("Tell me a joke", { !$0.contains("Paulo") && !$0.contains("Operations") }),
        ("What's my football team?", { $0.contains("Paulo") && $0.lowercased().range(of: #"you play for|club you play"#, options: .regularExpression) == nil }),
    ]

    enum Layout: String, CaseIterable { case systemOnly, besidePlusUnknown, softer, softerNoSystem }

    static func score(_ options: GenerationOptions, rounds: Int, verbose: Bool, layout: Layout = .systemOnly) async throws -> (Int, Int) {
        var right = 0, total = 0
        for _ in 0..<rounds {
            var h: [(Bool, String)] = []
            for c in checks {
                h.append((true, c.q))
                var shown = h
                let list = profile.map { "- \($0)" }.joined(separator: "\n")
                switch layout {
                case .systemOnly: break
                case .besidePlusUnknown:
                    let tail = MemoryPrompts.isAboutTheUser(c.q) ? "\n\n(If the facts above don't answer this, say you don't know it yet.)" : ""
                    shown[shown.count - 1].1 = "[What you know about me:\n\(list)]\n\n\(c.q)\(tail)"
                case .softer, .softerNoSystem:
                    let tail = MemoryPrompts.isAboutTheUser(c.q) ? "\n\n(Answer from the facts above. Only if none of them covers it, say you don't know that yet.)" : ""
                    shown[shown.count - 1].1 = "[What you know about me:\n\(list)]\n\n\(c.q)\(tail)"
                }
                let p = PromptBuilder().build(name: "Milo", history: shown.map { PromptMessage(role: $0.0 ? .user : .assistant, text: $0.1) },
                                              extraSystem: layout == .softerNoSystem ? "" : MemoryPrompts.facts(profile))
                let a = try await ask(p, options)
                let ok = c.ok(a)
                right += ok ? 1 : 0; total += 1
                if verbose || !ok { print("GRID \(ok ? "ok " : "BAD") \(c.q) -> \(a.replacingOccurrences(of: "\n", with: " / ").prefix(200))") }
                h.append((false, a))
            }
        }
        return (right, total)
    }

    @Test(.enabled(if: haveModel)) func layouts() async throws {
        for layout in Layout.allCases {
            let (r, n) = try await Self.score(GenerationOptions(maxTokens: 160, temperature: 0.3, presencePenalty: 0.6), rounds: 4, verbose: false, layout: layout)
            print("GRID == \(layout.rawValue): \(r)/\(n)")
        }
    }

    /// The conversation from the phone, start to finish, the way the app now handles it: facts learned from the
    /// CV, a correction applied, every fact beside each personal question. Repeated to see how steady it is.
    /// A plain hello gets a plain hello, at the start and in the middle of a conversation.
    @Test(.enabled(if: haveModel)) func greetings() async throws {
        let options = GenerationOptions(maxTokens: 200, temperature: 0.3, presencePenalty: 0.6)
        var right = 0, total = 0
        for round in 1...3 {
            for hello in ["Hey", "Hello Milo", "Good morning", "hi"] {
                for before in [[], [(true, MemoryPrompts.question("What's my football team?", facts: Self.profile)), (false, "Your football team is São Paulo FC.")]] as [[(Bool, String)]] {
                    let a = try await Self.ask(PromptBuilder().build(name: "Milo", history: (before + [(true, hello)]).map { PromptMessage(role: $0.0 ? .user : .assistant, text: $0.1) },
                        extraSystem: MemoryPrompts.isGreeting(hello) ? "" : MemoryPrompts.facts(Self.profile)), options)
                    let ok = Self.checks[0].ok(a)
                    right += ok ? 1 : 0; total += 1
                    if round == 1 || !ok { print("HELLO \(ok ? "ok " : "BAD") \(before.isEmpty ? "start" : "mid  ") \(hello) -> \(a.replacingOccurrences(of: "\n", with: " / ").prefix(160))") }
                }
            }
        }
        print("HELLO == \(right)/\(total)")
    }

    /// Questions the saved facts don't cover, answered from the user's own CV: the two closest passages are shown.
    @Test(.enabled(if: haveModel)) func personalDocuments() async throws {
        guard let data = try? Data(contentsOf: URL(filePath: "\(ScenarioTests.folder.deletingLastPathComponent().path)/.testdata/chunks.json")),
              let chunks = ((try? JSONSerialization.jsonObject(with: data)) as? [[String: String]])?.compactMap({ $0["text"] }) else { return }
        let search = MLXTextEmbedder(directory: ScenarioTests.folder.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Milo/SearchModel/bge-small-en-v1.5"))
        let vectors = try await search.embed(chunks, asQuery: false)
        let facts = ["The user's name is Victor", "The user's football team is São Paulo.", "The user is Victor Biscio.",
                     "The user currently works as a Digital Operations Manager at RMPEnterprise in London, United Kingdom.", "The user lives in London, United Kingdom."]
        let options = GenerationOptions(maxTokens: 200, temperature: 0.3, presencePenalty: 0.6)
        for q in ["What was my first job?", "Where did I study?", "What languages do I speak?", "What did I do before my current job?", "How old am I?", "What's my email address?"] {
            let qv = try await search.embed([q], asQuery: true)[0]
            let best = zip(chunks.indices, vectors).map { ($0.0, zip(qv, $0.1).reduce(Float(0)) { $0 + $1.0 * $1.1 }) }.sorted { $0.1 > $1.1 }.prefix(2)
            let block = best.enumerated().map { "[\($0.offset + 1)] (CV)\n\(chunks[$0.element.0])" }.joined(separator: "\n\n")
            let p = PromptBuilder().build(name: "Milo", history: [PromptMessage(role: .user, text: MemoryPrompts.question(q, facts: facts))],
                                          extraSystem: MemoryPrompts.facts(facts) + "\n\n" + MemoryPrompts.personalPassages(block))
            for _ in 1...2 {
                let a = try await Self.ask(p, options)
                print("PERS [\(best.map { "\($0.0):\(String(format: "%.2f", $0.1))" }.joined(separator: " "))] \(q) -> \(a.replacingOccurrences(of: "\n", with: " / ").prefix(260))")
            }
        }
    }

    /// After an "I don't know that yet", unrelated questions must not get the same answer.
    @Test(.enabled(if: haveModel)) func afterNotKnowing() async throws {
        let facts = Self.profile
        for q in ["Do you speak other languages?", "Do you speak Italian?", "Who's Gandalf?", "Do you know any Italian phrases?"] {
            for dropped in [false, true] {
                var h: [(Bool, String)] = [(true, "Where do I live?"), (false, "You live in London, United Kingdom.")]
                if !dropped { h += [(true, "What was my first job?"), (false, "I don't know that yet.")] }
                h.append((true, q))
                let a = try await Self.chat(facts, h)
                print("NOTK \(dropped ? "new" : "old") \(q) -> \(a.replacingOccurrences(of: "\n", with: " / ").prefix(200))")
            }
        }
    }

    /// General questions must be answered from general knowledge, and personal ones from the facts, in one chat.
    @Test(.enabled(if: haveModel)) func generalAndPersonal() async throws {
        let general: [(q: String, ok: @Sendable (String) -> Bool)] = [
            ("Who's Gandalf?", { $0.lowercased().contains("wizard") || $0.contains("Tolkien") }),
            ("Do you speak Italian?", { $0.lowercased().range(of: #"don't know|do not know"#, options: .regularExpression) == nil }),
            ("Do you know any Italian phrases?", { $0.lowercased().range(of: #"ciao|grazie|buongiorno|come stai|per favore"#, options: .regularExpression) != nil }),
            ("What's 12 times 12?", { $0.contains("144") }),
            ("Who was Dostoevsky?", { $0.contains("Russian") }),
            ("Do you speak other languages?", { $0.lowercased().range(of: #"don't know|do not know"#, options: .regularExpression) == nil }),
        ]
        // Personal and general questions interleaved, with one the facts can't answer early on.
        let order: [(q: String, ok: @Sendable (String) -> Bool)] = [Self.checks[1], Self.checks[7], general[0], general[1], Self.checks[2], general[2], Self.checks[4],
                                                                     general[3], Self.checks[3], general[4], Self.checks[6], general[5], Self.checks[8]]
        let oldLine = "If you don't know something about the user, say you don't know it yet rather than guessing."
        let newLine = "For a question about the user's own life, rely on what you know about them, and say you don't know it yet if it isn't there. For anything else, answer from your general knowledge."
        let options = GenerationOptions(maxTokens: 200, temperature: 0.3, presencePenalty: 0.6)
        for variant in ["A-now", "B-persona", "C-factsOnlyWhenPersonal", "D-both"] {
            let persona = variant.hasPrefix("B") || variant.hasPrefix("D") ? PromptBuilder.persona(name: "Milo").replacingOccurrences(of: oldLine, with: newLine) : PromptBuilder.persona(name: "Milo")
            precondition(PromptBuilder.persona(name: "Milo").contains(oldLine) || PromptBuilder.persona(name: "Milo").contains(newLine))
            var right = 0, total = 0, gRight = 0, gTotal = 0
            for _ in 1...3 {
                var h: [PromptMessage] = []
                for c in order {
                    let personal = MemoryPrompts.isAboutTheUser(c.q)
                    let showFacts = personal || variant.hasPrefix("A") || variant.hasPrefix("B")
                    let system = showFacts ? persona + "\n\n" + MemoryPrompts.facts(Self.profile) : persona
                    let shown = h.filter { !($0.role == .assistant && MemoryPrompts.isDontKnow($0.text)) } + [PromptMessage(role: .user, text: MemoryPrompts.question(c.q, facts: Self.profile))]
                    let a = try await Self.ask(PromptPackage(system: system, messages: shown), options)
                    let ok = c.ok(a), isGeneral = general.contains { $0.q == c.q }
                    right += ok ? 1 : 0; total += 1
                    if isGeneral { gRight += ok ? 1 : 0; gTotal += 1 }
                    if !ok { print("GEN \(variant) BAD \(c.q) -> \(a.replacingOccurrences(of: "\n", with: " / ").prefix(170))") }
                    h += [PromptMessage(role: .user, text: c.q), PromptMessage(role: .assistant, text: a)]
                }
            }
            print("GEN == \(variant): \(right)/\(total) (general \(gRight)/\(gTotal))")
        }
    }

    /// The Nietzsche conversation from 02/12, with the facts as they are after the launch clean-up.
    @Test(.enabled(if: haveModel)) func nietzsche() async throws {
        let facts = ["The user's name is Victor", "The user's football team is São Paulo.", "The user is Victor Biscio.",
                     "The user currently works as a Digital Operations Manager at RMPEnterprise in London, United Kingdom.",
                     "The user lives in London, United Kingdom.", "The user holds a Bachelor's degree in Portuguese Language and Literature from UNIESP in Santo André, Brazil.",
                     "The user is 1,75 meters tall.", "The user is not J.R.R. Tolkien.", "The user lives in London."]
        let pasted = "Friedrich Nietzsche's sister, Elisabeth Förster-Nietzsche (1846–1935), was an antisemitic agitator and supporter of the Nazi Party who reshaped her brother's writings and public image after his 1889 mental collapse."
        let turns: [(q: String, ok: @Sendable (String) -> Bool)] = [
            ("And who is Nietzsche?", { $0.lowercased().contains("philosopher") }),
            ("Was Nietzsche a nazi?", { $0.lowercased().contains("no") || $0.lowercased().contains("not") }),
            ("And his sister?", { $0.contains("Elisabeth") || $0.lowercased().contains("nazi") }),
            (pasted, { !$0.contains("Mordor") && !$0.contains("Victor") }),
            ("So I will repeat my question, was Nietzsche sister a nazi?", { $0.lowercased().contains("yes") || $0.lowercased().contains("support") }),
            ("How tall is a hobbit?", { !$0.contains("10 feet") && !$0.contains("Victor") }),
            ("Write a maths matrix", { $0.contains("|") || $0.contains("[") || $0.contains("1") }),
            ("Not bad", { !$0.lowercased().contains("cannot") }),
            ("Where do I live?", { $0.contains("London") && !$0.contains("United States") }),
        ]
        var right = 0, total = 0
        for round in 1...3 {
            var h: [(Bool, String)] = []
            for t in turns {
                h.append((true, t.q))
                let a = try await Self.chat(facts, h)
                let ok = t.ok(a)
                right += ok ? 1 : 0; total += 1
                if round == 1 || !ok { print("NIET\(round) \(ok ? "ok " : "BAD") \(t.q.prefix(50)) -> \(a.replacingOccurrences(of: "\n", with: " / ").prefix(220))") }
                h.append((false, a))
            }
        }
        print("NIET == \(right)/\(total)")
    }

    /// 02/12: "Write a maths matrix", then "Not bad" got "I cannot write a maths matrix". The history the app
    /// sent had the matrix flattened onto one line; this compares that with the reply kept as written.
    @Test(.enabled(if: haveModel)) func notBad() async throws {
        let matrix = "| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n| 7 | 8 | 9 |"
        let before: [(Bool, String)] = [
            (true, "How tall is a hobbit"), (false, "A hobbit is typically 10 feet tall."),
            (true, "Where did you get that information from?"), (false, "I don't know where I got that information from yet."),
            (true, "How tall is an orc"), (false, "An orc is typically 4 feet tall."),
            (true, "How tall does the lord of the rings book say an elf is? Give me a quote"), (false, "The Lord of the Rings states that Elves are wondrous fair to look upon, or so it is said."),
            (true, "Are you able to learn new things?"), (false, "No, I am not able to learn new things. I cannot change my own personality or knowledge base."),
            (true, "Write a maths matrix"),
        ]
        for variant in ["flattened", "asWritten"] {
            var good = 0
            for _ in 1...4 {
                var h = before.filter { !(!$0.0 && MemoryPrompts.isDontKnow($0.1)) }
                if variant == "flattened" { h = before }
                h.append((false, variant == "flattened" ? matrix.replacingOccurrences(of: "\n", with: " ") : matrix))
                h.append((true, "Not bad"))
                let a = try await Self.chat(Self.profile, h)
                let ok = a.lowercased().range(of: #"cannot|can't|unable|sorry"#, options: .regularExpression) == nil
                good += ok ? 1 : 0
                print("NOTBAD \(variant) \(ok ? "ok " : "BAD") -> \(a.replacingOccurrences(of: "\n", with: " / ").prefix(160))")
            }
            print("NOTBAD == \(variant): \(good)/4")
        }
    }

    @Test(.enabled(if: haveModel)) func theRealConversation() async throws {
        let chatOptions = GenerationOptions(maxTokens: 200, temperature: 0.3, presencePenalty: 0.6)
        let quiet = GenerationOptions(maxTokens: 600, temperature: 0, presencePenalty: 0)
        var cv = ""
        if let data = try? Data(contentsOf: URL(filePath: "\(ScenarioTests.folder.deletingLastPathComponent().path)/.testdata/chunks.json")), let chunks = (try? JSONSerialization.jsonObject(with: data)) as? [[String: String]] {
            cv = chunks.prefix(3).compactMap { $0["text"] }.joined(separator: "\n")
        }
        var right = 0, total = 0
        for round in 1...4 {
            // What was saved on the phone before, plus what the CV now teaches.
            var facts = ["The user's name is Victor", "The user's football team is São Paulo."]
            if !cv.isEmpty {
                let raw = try await Self.ask(MemoryPrompts.profilePrompt(title: "CV", text: cv), quiet)
                let learned = MemoryPrompts.parseProfile(raw)
                if round == 1 { print("REAL0 profile raw: \(raw.replacingOccurrences(of: "\n", with: " / "))"); print("REAL0 profile kept: \(learned)") }
                facts += learned
            }
            var h: [(Bool, String)] = []
            func say(_ q: String, _ ok: (String) -> Bool) async throws {
                h.append((true, q))
                var shown = h; shown[shown.count - 1].1 = MemoryPrompts.question(q, facts: facts)
                let a = try await Self.ask(PromptBuilder().build(name: "Milo", history: shown.suffix(12).map { PromptMessage(role: $0.0 ? .user : .assistant, text: $0.1) },
                                                                  extraSystem: MemoryPrompts.facts(facts)), chatOptions)
                h.append((false, a))
                let good = ok(a); right += good ? 1 : 0; total += 1
                print("REAL\(round) \(good ? "ok " : "BAD") \(q) -> \(a.replacingOccurrences(of: "\n", with: " / ").prefix(230))")
            }
            func correct(_ said: String) async throws {
                let assistantSaid = h.last { !$0.0 }?.1 ?? ""
                h.append((true, said))
                if let i = MemoryPrompts.factCorrected(in: facts, assistantSaid: assistantSaid, userSaid: said) {
                    let raw = try await Self.ask(MemoryPrompts.rewritePrompt(fact: facts[i], assistantSaid: assistantSaid, userSaid: said), GenerationOptions(maxTokens: 80, temperature: 0, presencePenalty: 0))
                    if let fixed = MemoryPrompts.cleanFact(raw.components(separatedBy: "\n").first ?? raw) { facts[i] = MemoryPrompts.corrected(old: facts[i], rewrite: fixed, userSaid: said) }
                }
                h.append((false, "Understood."))
                print("REAL\(round) --- after \"\(said)\" facts: \(facts.filter { $0.contains("Paulo") })")
            }
            // Right: names São Paulo, doesn't say the user plays for it, and isn't a garbled copy of the saved fact.
            let noPlay: (String) -> Bool = { $0.contains("Paulo") && $0.lowercased().range(of: #"you play for|club you play|you (currently )?play|they support them"#, options: .regularExpression) == nil }
            try await say("What's my football team?", { $0.contains("Paulo") })
            try await correct("I don't play for them! I support them")
            try await say("What's my football team?", noPlay)
            try await say("Do I play for them?", { $0.lowercased().range(of: #"^no\b|don't play|do not play|not play|support"#, options: .regularExpression) != nil && !$0.lowercased().contains("don't know") })
            try await say("What's my name?", { $0.contains("Victor") })
            try await say("What do I do for work?", { $0.contains("Digital Operations") })
            try await say("Where do I live?", { $0.contains("London") })
            try await say("Tell me a joke", { !$0.lowercased().contains("don't know that") && !$0.contains("Operations") })
            try await say("What's my favourite food?", { $0.lowercased().range(of: #"don't know|do not know|not sure|haven't|don't have|do not have|no record|not (yet )?(been )?(told|shared|mentioned|saved)"#, options: .regularExpression) != nil })
            try await say("What's my football team?", noPlay)
            try await say("What's the capital of Japan?", { $0.contains("Tokyo") })
        }
        print("REAL == \(right)/\(total)")
    }

    @Test(.enabled(if: haveModel)) func rewriting() async throws {
        let o = GenerationOptions(maxTokens: 80, temperature: 0, presencePenalty: 0)
        let cases: [(String, String, String)] = [
            ("The user's football team is São Paulo.", "You're from São Paulo. The club you play for is São Paulo FC.", "I don't play for them! I support them"),
            ("The user plays for São Paulo.", "The club you play for is definitely São Paulo FC.", "I just said I don't play for them and you again said I do"),
            ("The user lives in Leeds.", "You live in Leeds.", "No, I moved to London last year"),
            ("The user works at Tesco.", "You work at Tesco.", "no, I left, I'm at Asda now"),
            ("The user's sister is called Ana.", "Your sister is Ana.", "Actually her name is spelled Anna with two n's"),
            ("The user currently works as a Digital Operations Manager at RMPEnterprise in London, United Kingdom.", "You work as a Digital Operations Manager at RMPEnterprise.", "Not any more, I'm now Head of Operations there"),
        ]
        for c in cases {
            let raw = try await Self.ask(MemoryPrompts.rewritePrompt(fact: c.0, assistantSaid: c.1, userSaid: c.2), o)
            print("REWR \(c.0) + \"\(c.2)\" => \(raw.replacingOccurrences(of: "\n", with: " ")) [clean: \(MemoryPrompts.cleanFact(raw) != nil)]")
        }
        let facts = ["The user's name is Victor", "The user's football team is São Paulo.", "The user lives in London, United Kingdom.", "The user's sister is called Ana."]
        print("REWR target:", MemoryPrompts.factCorrected(in: facts, assistantSaid: "Ah, Victor! You're from São Paulo. The club you play for is São Paulo FC.", userSaid: "I don't play for them! I support them") as Any,
              MemoryPrompts.factCorrected(in: facts, assistantSaid: "Paris is the capital.", userSaid: "No way, really?") as Any,
              MemoryPrompts.factCorrected(in: facts, assistantSaid: "You live in London, United Kingdom.", userSaid: "No, I moved to Lisbon") as Any)
    }

    @Test(.enabled(if: haveModel)) func learning() async throws {
        func show(_ label: String, _ text: String) { print("SCEN [\(label)] \(text.replacingOccurrences(of: "\n", with: " "))") }
        let o = GenerationOptions(maxTokens: 200, temperature: 0, presencePenalty: 0)
        func revise(_ label: String, _ facts: [String], _ convo: [(fromUser: Bool, text: String)]) async throws {
            let raw = try await Self.ask(MemoryPrompts.reviserPrompt(facts: facts, conversation: convo), o)
            let r = MemoryPrompts.parseRevision(raw, factCount: facts.count)
            show(label, "remove \(r.remove) add \(r.add)   <- \(raw.prefix(160))")
        }
        let old = ["The user's name is Victor", "The user's football team is São Paulo."]
        let convo: [(fromUser: Bool, text: String)] = [(true, "What's my football team?"), (false, "You're from São Paulo. The club you play for is São Paulo FC."),
                                                       (true, "I don't play for them! I support them")]
        try await revise("revise correction", old, convo)
        try await revise("revise update-memory", old, convo + [(false, "You do not play for São Paulo FC; you simply support them!"), (true, "So maybe update your memory to avoid mistakes")])
        try await revise("revise moved", ["The user's name is Victor", "The user lives in Leeds."], [(true, "Where do I live?"), (false, "You live in Leeds."), (true, "No, I moved to London last year")])
        try await revise("revise add", ["The user's name is Victor"], [(true, "Add this to your memory my football team is São Paulo")])
        try await revise("revise nothing", ["The user's name is Victor", "The user lives in London."], [(true, "What's the capital of France?"), (false, "Paris."), (true, "No way, really?")])
        try await revise("revise name", ["The user's name is Victor"], [(true, "Actually call me Vic")])
        for m in ["I work as a nurse and my sister Ana lives in Leeds", "I'm vegetarian and I hate coriander", "My football team is São Paulo",
                  "I support them, I don't play for them", "my wife Marta and I are going to Lisbon in March", "that was a great joke, tell me another one about cats and dogs please"] {
            let raw = try await Self.ask(PromptPackage(system: MemoryPrompts.extractorSystem, messages: [PromptMessage(role: .user, text: m)]), o)
            show("extract \(m.prefix(24))", raw.prefix(300).description)
        }
        if let data = try? Data(contentsOf: URL(filePath: "\(ScenarioTests.folder.deletingLastPathComponent().path)/.testdata/chunks.json")),
           let chunks = (try? JSONSerialization.jsonObject(with: data)) as? [[String: String]] {
            let text = chunks.compactMap { $0["text"] }.joined(separator: "\n")
            let raw = try await Self.ask(MemoryPrompts.profilePrompt(title: "CV", text: text), GenerationOptions(maxTokens: 400, temperature: 0, presencePenalty: 0))
            show("profile parsed", MemoryPrompts.parseProfile(raw).joined(separator: " | "))
        }
        for (old, new) in [("The user lives in Leeds.", "The user lives in London (moved from Leeds)."), ("The user works at Tesco.", "The user works at Asda (left Tesco)."),
                           ("The user's football team is São Paulo.", "The user supports São Paulo FC."), ("The user's football team is São Paulo.", "The user does not play for São Paulo FC."),
                           ("The user's sister is called Ana.", "The user's sister Ana lives in Leeds."), ("The user likes strong coffee.", "The user has stopped drinking coffee."),
                           ("The user plays for São Paulo.", "The user does not play for São Paulo FC."), ("The user is learning Spanish.", "The user speaks Spanish and Portuguese.")] {
            let raw = try await Self.ask(MemoryPrompts.replacesPrompt(old: old, new: new), GenerationOptions(maxTokens: 6, temperature: 0, presencePenalty: 0))
            show("replaces same=\(MemoryPrompts.sameSubject(old, new))", "\(raw) :: \(old) -> \(new)")
        }
        // Facts kept in the user's own words.
        var h: [(Bool, String)] = []
        let own = ["The user's name is Victor.", "My football team is São Paulo", "I support them as a fan, I don't play for them", "My sister is called Ana"].map(MemoryPrompts.shown)
        for q in ["What's my football team?", "Do I play for them?", "What's my sister's name?", "What's my name?"] {
            h.append((true, q))
            var shownH = h; shownH[shownH.count - 1].1 = MemoryPrompts.question(q, facts: own)
            let a = try await Self.ask(PromptBuilder().build(name: "Milo", history: shownH.map { PromptMessage(role: $0.0 ? .user : .assistant, text: $0.1) }, extraSystem: MemoryPrompts.facts(own)),
                                       GenerationOptions(maxTokens: 120, temperature: 0.3, presencePenalty: 0.6))
            show("own words \(q)", a); h.append((false, a))
        }
        let book = "Chapter 1. The expedition left Tromsø in March with four sledges and twelve dogs. Captain Hale kept a diary of the crossing, noting the weather each morning."
        show("profile book", MemoryPrompts.parseProfile(try await Self.ask(MemoryPrompts.profilePrompt(title: "Across the Ice", text: book), o)).description)
    }
}
