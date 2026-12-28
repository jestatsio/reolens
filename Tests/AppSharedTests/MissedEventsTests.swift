import Testing
@testable import AppShared

/// Motion that only polling saw means the event connection delivers nothing.
@Suite("Missed events")
struct MissedEventsTests {
    private let start = ContinuousClock.now
    private func at(_ seconds: Int) -> ContinuousClock.Instant { start + .seconds(seconds) }

    @Test("Motion without an event asks for a new connection, after time for the event to come")
    func missed() {
        let missed = Watch()
        #expect(!missed.polled(channel: 0, isMoving: false, at: at(0)))
        #expect(!missed.polled(channel: 0, isMoving: true, at: at(10)))
        #expect(!missed.polled(channel: 0, isMoving: true, at: at(20)))
        // Also when the motion is over by then.
        #expect(missed.polled(channel: 0, isMoving: false, at: at(30)))
        #expect(!missed.polled(channel: 0, isMoving: false, at: at(40)))
    }

    @Test("An event just before or after the poll is enough")
    func heard() {
        let before = Watch()
        before.heard(at: at(5))
        #expect(!before.polled(channel: 0, isMoving: true, at: at(10)))
        #expect(!before.polled(channel: 0, isMoving: true, at: at(60)))

        let after = Watch()
        #expect(!after.polled(channel: 0, isMoving: true, at: at(10)))
        after.heard(at: at(12))
        #expect(!after.polled(channel: 0, isMoving: true, at: at(60)))
    }

    @Test("Motion that goes on for long is no new motion")
    func longMotion() {
        let missed = Watch()
        missed.heard(at: at(0))
        for second in stride(from: 1, to: 600, by: 10) {
            #expect(!missed.polled(channel: 0, isMoving: true, at: at(second)))
        }
    }

    @Test("A quiet camera never asks")
    func quiet() {
        let missed = Watch()
        for second in stride(from: 0, to: 100_000, by: 10) {
            #expect(!missed.polled(channel: 0, isMoving: false, at: at(second)))
        }
    }

    @Test("A camera that never sends events is asked every ten minutes at most")
    func rarely() {
        let missed = Watch()
        let times = stride(from: 0, through: 1800, by: 10).filter {
            missed.polled(channel: 0, isMoving: $0 % 60 < 30, at: at($0))
        }
        #expect(times == [20, 620, 1220])
    }
}

/// `#expect` can't call a mutating function.
private final class Watch {
    private var missed = MissedEvents()
    func heard(at now: ContinuousClock.Instant) { missed.heard(at: now) }
    func polled(channel: Int, isMoving: Bool, at now: ContinuousClock.Instant) -> Bool {
        missed.polled(channel: channel, isMoving: isMoving, at: now)
    }
}
