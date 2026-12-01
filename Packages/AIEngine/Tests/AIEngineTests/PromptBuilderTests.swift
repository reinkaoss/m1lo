import Testing
@testable import AIEngine

private func msg(_ role: PromptMessage.Role, _ text: String) -> PromptMessage { PromptMessage(role: role, text: text) }

struct PromptBuilderTests {
    /// 1 token per character, so budgets are easy to reason about.
    private func builder(context: Int, reply: Int = 0) -> PromptBuilder {
        PromptBuilder(contextTokens: context, replyTokens: reply, perMessageOverhead: 0, countTokens: { $0.count })
    }

    @Test func personaUsesTheName() {
        let p = PromptBuilder().build(name: "Pip", history: [msg(.user, "Hi")])
        #expect(p.system.contains("You are Pip"))
        #expect(p.messages == [msg(.user, "Hi")])
    }

    @Test func keepsEverythingThatFits() {
        let history = [msg(.user, "aaaa"), msg(.assistant, "bbbb"), msg(.user, "cccc")]
        let b = builder(context: PromptBuilder.persona(name: "M").count + 12)
        #expect(b.build(name: "M", history: history).messages == history)
    }

    @Test func dropsTheOldestFirstAndStartsOnAUserTurn() {
        let history = [msg(.user, "old question"), msg(.assistant, "old answer"),
                       msg(.user, "new q"), msg(.assistant, "new a"), msg(.user, "latest")]
        // Room for the last three messages only; "old answer" alone would also fit but is dropped
        // so the window doesn't start with an assistant turn.
        let room = "new q".count + "new a".count + "latest".count + "old answer".count
        let b = builder(context: PromptBuilder.persona(name: "M").count + room)
        let kept = b.build(name: "M", history: history).messages.map(\.text)
        #expect(kept == ["new q", "new a", "latest"])
    }

    @Test func reservesRoomForTheReply() {
        let history = [msg(.user, "aaaa"), msg(.assistant, "bbbb"), msg(.user, "cccc")]
        let b = builder(context: PromptBuilder.persona(name: "M").count + 12, reply: 8)
        #expect(b.build(name: "M", history: history).messages.map(\.text) == ["cccc"])
    }

    @Test func anOverlongLatestMessageIsShortenedNotDropped() {
        let long = String(repeating: "x", count: 500) + "THE END"
        let b = builder(context: PromptBuilder.persona(name: "M").count + 100)
        let kept = b.build(name: "M", history: [msg(.user, "earlier"), msg(.user, long)]).messages
        #expect(kept.count == 1)
        #expect(kept[0].text.count <= 100)
        #expect(kept[0].text.hasSuffix("THE END"))
        #expect(kept[0].text.contains("…"))
    }

    @Test func defaultEstimateIsCautious() {
        // English averages about 4 characters per token; the estimate should overcount, not undercount.
        let sentence = "The quick brown fox jumps over the lazy dog, then has a nap in the sun."
        #expect(PromptBuilder.estimateTokens(sentence) >= sentence.count / 4)
    }

    @Test func statsComputeTokensPerSecond() {
        #expect(GenerationStats(promptTokens: 10, generatedTokens: 50, promptSeconds: 1, generateSeconds: 2).tokensPerSecond == 25)
        #expect(GenerationStats(promptTokens: 0, generatedTokens: 0, promptSeconds: 0, generateSeconds: 0).tokensPerSecond == 0)
    }
}
