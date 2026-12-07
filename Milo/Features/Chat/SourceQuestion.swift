import AIEngine
import Foundation

/// "Where did you get that from?": answered from what Milo actually had for its last reply, rather than
/// left to the model, which can't see where its own words came from.
enum SourceQuestion {
    static func asks(_ text: String) -> Bool {
        text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").range(of:
            #"\b(where|how) (did|do) you (get|find|learn|read|know|hear)\b|\bwhat('s| is| are) (your|the) sources?\b|^\W*(source|sources)\W*$|\b(did|didn't|did not) you (read|get|find|take) (that|this|it)\b|\byou didn't read (that|this|it)\b|\bhow do you know (that|this)\b|\bwhere('s| is) (that|this) from\b"#,
            options: .regularExpression) != nil
    }

    static func answer(_ text: String, messages: [ChatMessage]) -> Interception? {
        guard asks(text), let i = messages.lastIndex(where: { $0.role == .assistant && $0.state == .complete }) else { return nil }
        let reply = messages[i]
        let question = messages[..<i].last { $0.role == .user }?.text ?? ""
        let sources = reply.context?.sources ?? []
        if !sources.isEmpty {
            var byTitle: [(String, [Int])] = []
            for s in sources {
                if let j = byTitle.firstIndex(where: { $0.0 == s.title }) { if let p = s.page { byTitle[j].1.append(p) } }
                else { byTitle.append((s.title, s.page.map { [$0] } ?? [])) }
            }
            let list = byTitle.map { t, pages in
                "\u{201C}\(t)\u{201D}" + (pages.isEmpty ? "" : ", page\(pages.count > 1 ? "s" : "") " + pages.sorted().map(String.init).joined(separator: ", "))
            }.joined(separator: " and ")
            return Interception(reply: "For that answer I was given passages from \(list) in your library. Tap the source under my reply to read them and check I got it right.",
                                context: MessageContext(sources: sources))
        }
        if MemoryPrompts.isAboutTheUser(question), let ids = reply.context?.memoryIDs, !ids.isEmpty {
            return Interception(reply: "From what I remember about you. You can see and change those memories in Settings \u{2192} Memories.")
        }
        return Interception(reply: "Not from your documents or memories: that came from my general knowledge, learnt before I was put on this iPhone, so it can be wrong. To check a book, name it, for example \u{201C}what does The Lord of the Rings say about that?\u{201D}")
    }
}
