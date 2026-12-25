import Foundation
import Testing
@testable import AppShared

@MainActor
@Suite("One search at a time per hub", .timeLimit(.minutes(1)))
struct SearchLineTests {
    /// Notes which searches ran, and how many at a time.
    @MainActor
    private final class Hub {
        private(set) var asked: [String] = []
        private(set) var mostAtOnce = 0
        private var atOnce = 0

        func search(_ name: String, until gate: AsyncSignal? = nil) async {
            asked.append(name)
            atOnce += 1
            mostAtOnce = max(mostAtOnce, atOnce)
            await gate?.wait()
            for _ in 0..<5 { await Task.yield() }
            atOnce -= 1
        }
    }

    private struct Refused: Error {}

    private let line = SearchLine()
    private let hub = Hub()

    /// Stands in line before this returns.
    private func ask(_ name: String, first: Bool = false) async -> Task<Void, any Error> {
        let before = line.waitingCount
        let task = Task { try await line.run(first: first) { await hub.search(name) } }
        await waitUntil { line.waitingCount > before }
        return task
    }

    /// The hub is at work until `gate` opens.
    private func occupy(until gate: AsyncSignal) async -> Task<Void, any Error> {
        let task = Task { try await line.run { await hub.search("running", until: gate) } }
        await waitUntil { !hub.asked.isEmpty }
        return task
    }

    @Test("they run one after another, in the order they came")
    func order() async throws {
        let gate = AsyncSignal(), running = await occupy(until: gate)
        let tasks = [running, await ask("a"), await ask("b"), await ask("c")]
        #expect(hub.asked == ["running"])
        gate.release()
        for task in tasks { try await task.value }
        #expect(hub.asked == ["running", "a", "b", "c"])
        #expect(hub.mostAtOnce == 1)
    }

    @Test("what the person has opened goes before everything that waits")
    func opened() async throws {
        let gate = AsyncSignal(), running = await occupy(until: gate)
        let tasks = [
            running, await ask("a"), await ask("b"), await ask("opened", first: true), await ask("opened next", first: true),
        ]
        gate.release()
        for task in tasks { try await task.value }
        #expect(hub.asked == ["running", "opened", "opened next", "a", "b"])
    }

    @Test("one that is canceled leaves the line at once, and the others still get their turn")
    func canceledWaiter() async throws {
        let gate = AsyncSignal(), running = await occupy(until: gate)
        let gone = await ask("gone"), next = await ask("next")
        gone.cancel()
        // While the hub is still at work.
        await #expect(throws: CancellationError.self) { try await gone.value }
        #expect(line.waitingCount == 1)
        gate.release()
        try await running.value
        try await next.value
        #expect(hub.asked == ["running", "next"])
    }

    @Test("one that was canceled before it came never runs, and takes no turn")
    func canceledBefore() async throws {
        let late = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await line.run { await hub.search("late") }
        }
        await #expect(throws: CancellationError.self) { try await late.value }
        try await line.run { await hub.search("next") }
        #expect(hub.asked == ["next"])
    }

    @Test("a search that fails or is canceled while it runs lets the next one go")
    func released() async throws {
        await #expect(throws: Refused.self) { try await line.run { throw Refused() } }

        let gate = AsyncSignal(), running = await occupy(until: gate), next = await ask("next")
        running.cancel()
        gate.release()
        try await next.value
        #expect(hub.asked == ["running", "next"])
        #expect(line.waitingCount == 0)
    }

    @Test("two hubs don't wait for each other")
    func twoHubs() async throws {
        let gate = AsyncSignal(), running = await occupy(until: gate)
        try await SearchLine().run { await hub.search("other hub") }
        #expect(hub.asked == ["running", "other hub"])
        gate.release()
        try await running.value
    }
}
