import Testing
@testable import AppShared

@Suite("Taking turns to open streams", .timeLimit(.minutes(1)))
struct LivePlayerStartGateTests {
    @Test("callers that arrive together still go one at a time")
    func turnsAreSpaced() async {
        let gate = LivePlayerStartGate()
        let start = ContinuousClock.now
        await withTaskGroup { group in
            for _ in 1...3 { group.addTask { await gate.acquire() } }
            for await isMyTurn in group { #expect(isMyTurn) }
        }
        // Only a lower bound, so a slow machine can't fail it.
        #expect(start.duration(to: .now) >= .seconds(1))
    }

    @Test("a canceled caller gives up its turn")
    func canceledCallerTakesNoTurn() async {
        // Long enough that the wait can't end before the cancel.
        let gate = LivePlayerStartGate(minStartIntervalSeconds: 50)
        #expect(await gate.acquire())
        let lastTurn = await gate.lastStartTime

        let waiting = Task { await gate.acquire() }
        try? await Task.sleep(for: .milliseconds(50))
        waiting.cancel()

        #expect(await waiting.value == false)
        #expect(await gate.lastStartTime == lastTurn)
    }
}
