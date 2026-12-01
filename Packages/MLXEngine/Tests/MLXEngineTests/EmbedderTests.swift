import Foundation
import Testing
@testable import MLXEngine

struct EmbedderTests {
    static let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Milo/SearchModel/bge-small-en-v1.5")
    static var haveModel: Bool { MLXTextEmbedder.isModelFolder(folder) }

    static let passages = [
        "Ada was raised in Leeds by her grandmother, who ran a small bakery near the canal. She left for university at eighteen.",
        "The harbour password changes every Tuesday. This week it is LIGHTHOUSE-42, and the night guard keeps a copy.",
        "Photosynthesis converts light energy into chemical energy stored in glucose. Chlorophyll absorbs mostly red and blue light.",
        "Professional experience: Senior Developer at Northwind, 2021 to present. Led a team of five building payment systems.",
        "In chapter three the expedition crosses the glacier and loses two sledges of supplies to a crevasse.",
        "To make the sauce, simmer tomatoes with garlic and basil for twenty minutes, then season with salt.",
    ]
    static let questions: [(String, Int)] = [
        ("Where did Ada grow up?", 0), ("what's the code to get into the harbour", 1), ("how do plants make food", 2),
        ("what was his most recent job", 3), ("what happened on the ice", 4), ("how long do I cook the tomato sauce", 5),
        ("who looked after her as a child", 0), ("which colours of light does chlorophyll take in", 2), ("how many people did he manage", 3),
        ("hey how are you today", -1), ("what's the biggest country in the world", -1), ("tell me a joke", -1),
        ("what is 12 times 9", -1), ("remind me what we said about the weather", -1), ("who won the world cup in 1966", -1),
        ("can you make this sentence shorter", -1), ("what's your name", -1), ("write a poem about autumn", -1),
    ]

    /// The real model on real questions: prints every score, so the relevance threshold is chosen from measurements.
    @Test(.enabled(if: haveModel)) func separatesRelevantFromIrrelevant() async throws {
        let embedder = MLXTextEmbedder(directory: Self.folder)
        let p = try await embedder.embed(Self.passages, asQuery: false)
        #expect(p.count == 6 && p[0].count == 384)
        #expect(abs(p[0].map { $0 * $0 }.reduce(0, +) - 1) < 0.01)   // unit length
        var lowestRight: Float = 1, highestWrong: Float = 0, found = 0
        for (q, want) in Self.questions {
            let v = try await embedder.embed([q], asQuery: true)[0]
            let scores = p.map { zip(v, $0).map(*).reduce(0, +) }
            let best = scores.enumerated().max { $0.element < $1.element }!
            print("EMBED \(q.padding(toLength: 46, withPad: " ", startingAt: 0)) best=\(best.offset) \(String(format: "%.2f", best.element)) want=\(want)")
            if want >= 0 {
                #expect(best.offset == want, "\(q)")
                lowestRight = min(lowestRight, scores[want])
                if scores[want] >= MLXTextEmbedder.relevanceThreshold { found += 1 }
            } else {
                highestWrong = max(highestWrong, best.element)
            }
        }
        print("EMBED lowest relevant \(lowestRight), highest irrelevant \(highestWrong)")
        #expect(highestWrong < MLXTextEmbedder.relevanceThreshold)   // ordinary chat never pulls in a passage
        #expect(found >= 8)                                           // and nearly every real question finds its passage
    }
}
