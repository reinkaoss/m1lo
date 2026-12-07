import AIEngine
import Foundation

/// Asks the model for memories in a strict JSON shape, then validates everything in code.
/// Small models get this wrong often: anything malformed is dropped silently.
enum MemoryExtractor {
    struct Candidate: Equatable, Sendable {
        var text: String
        var category: Memory.Category
    }

    static var system: String { MemoryPrompts.extractorSystem }
    static func prompt(for userText: String) -> PromptPackage {
        PromptPackage(system: system, messages: [PromptMessage(role: .user, text: userText)])
    }

    static let options = GenerationOptions(maxTokens: 160, temperature: 0)

    /// Is this message worth asking the model about at all?
    static func worthExtracting(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 15, t.split(separator: " ").count >= 4 else { return false }
        if t.hasSuffix("?") { return false }
        let lower = t.lowercased()
        return [" i ", "i'm", "i am", "my ", "i've", "i like", "i love", "i hate", "i want", "we "]
            .contains { (" " + lower).contains($0) }
    }

    /// Parses and validates model output. Never throws; returns [] for anything off.
    static func parse(_ output: String) -> [Candidate] {
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"), start < end,
              let data = String(output[start...end]).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["memories"] as? [[String: Any]] else { return [] }
        var out: [Candidate] = []
        for item in items.prefix(3) {
            guard var text = (item["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let clean = MemoryPrompts.cleanFact(text) else { continue }
            let category = (item["category"] as? String).flatMap({ Memory.Category(rawValue: $0.lowercased()) }) ?? .other
            text = clean
            if !out.contains(where: { normalised($0.text) == normalised(text) }) {
                out.append(Candidate(text: text, category: category))
            }
        }
        return out
    }

    static func normalised(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }
            .split(separator: " ").joined(separator: " ")
    }

    /// True if `text` says the same as one of `existing` (same words, ignoring "the user" and order).
    static func isDuplicate(_ text: String, of existing: [String]) -> Bool {
        let filler: Set<Substring> = ["the", "user", "users", "user's", "a", "an", "is", "has"]
        func words(_ s: String) -> Set<Substring> { Set(normalised(s).split(separator: " ")).subtracting(filler) }
        let new = words(text)
        guard !new.isEmpty else { return true }
        return existing.contains { old in
            let o = words(old)
            let overlap = Double(new.intersection(o).count) / Double(max(new.count, o.count))
            return overlap >= 0.8
        }
    }

    /// "Update your memory", "remember that", "no, a memory": save what was just said, with no fact in the message itself.
    static func asksToUpdate(_ text: String) -> Bool {
        text.lowercased().range(of: #"\b(update|fix|correct|change|refresh|add (this|that|it) to|save (this|that|it) (to|in))\b.*\b(your|my|the) (memory|memories|notes)\b|^\W*(please )?(remember|save|note|memori[sz]e) (that|this|it)\W*$|^\W*(no,? )?(a|your|in your) memory\b"#,
                                options: .regularExpression) != nil
    }

    /// The user is putting Milo right: "No, I…", "I don't…", "I just said…", "that's wrong".
    static func isCorrection(_ text: String) -> Bool {
        text.lowercased().range(of: #"^\W*(no\b|nope\b|wrong\b|incorrect\b|that'?s (wrong|not|incorrect)|not (true|right|quite)|actually\b|i (don'?t|do not|didn'?t|never|am not)\b|i'm not\b|i just (said|told)|i (said|told you)|you('re| are) wrong|you got (it|that) wrong)"#,
                                options: .regularExpression) != nil
    }

    /// "Remember that my sister is called Ana" → "my sister is called Ana".
    static func explicitRequest(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [
            #"^(?:please\s+)?(?:can you\s+)?remember(?:\s+that)?[:,]?\s+(.+)$"#,
            #"^(?:please\s+)?don'?t forget(?:\s+that)?[:,]?\s+(.+)$"#,
            #"^(?:please\s+)?make a note(?:\s+that)?[:,]?\s+(.+)$"#,
            #"^(?:please\s+)?(?:can you\s+)?(?:add|save|put|store|keep|note)(?:\s+(?:this|that|it))?(?:\s+down)?\s+(?:to|in)\s+(?:your|my|the)\s+(?:memory|memories|notes)[:,]?\s+(?:that\s+)?(.+)$"#,
            #"^(?:please\s+)?(?:can you\s+)?update\s+your\s+(?:memory|memories|notes)(?:\s*[:,]\s*|\s+(?:that|with|to say)\s+)(.+)$"#,
            #"^(?:please\s+)?(?:from now on\s+)?(call me\s+.+)$"#,
        ]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive, .dotMatchesLineSeparators]),
                  let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
                  let r = Range(m.range(at: 1), in: t) else { continue }
            var fact = String(t[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            while let last = fact.last, ".!?".contains(last) { fact.removeLast() }
            guard fact.count >= 3, fact.count <= 300 else { return nil }
            return fact.prefix(1).uppercased() + fact.dropFirst()
        }
        return nil
    }
}
