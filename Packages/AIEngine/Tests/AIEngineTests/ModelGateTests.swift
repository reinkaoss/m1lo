import Foundation
import Testing
@testable import AIEngine

struct ModelGateTests {
    actor Log { var events: [String] = []; func add(_ e: String) { events.append(e) } }

    @Test func onlyOneRunsAtATimeInOrder() async {
        let gate = ModelGate()
        let log = Log()
        await gate.acquire()                       // something is already using the model
        async let a: Void = gate.run { await log.add("a start"); try? await Task.sleep(for: .milliseconds(30)); await log.add("a end") }
        try? await Task.sleep(for: .milliseconds(20))
        async let b: Void = gate.run { await log.add("b start"); await log.add("b end") }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await log.events.isEmpty)          // both wait
        await gate.release()
        _ = await (a, b)
        #expect(await log.events == ["a start", "a end", "b start", "b end"])
    }

    @Test func aThrowingUserStillReleases() async {
        let gate = ModelGate()
        struct Boom: Error {}
        do { try await gate.run { throw Boom() } } catch {}
        await gate.run {}                          // would hang if the gate were still held
    }
}
