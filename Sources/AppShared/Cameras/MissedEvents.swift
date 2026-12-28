import Foundation

/// Notices an event connection that looks open and delivers nothing: polling
/// sees motion begin, and no event comes.
struct MissedEvents {
    private var lastEvent: ContinuousClock.Instant?
    private var moving: Set<Int> = []
    private var unheardSince: ContinuousClock.Instant?
    private var lastRestart: ContinuousClock.Instant?

    mutating func heard(at now: ContinuousClock.Instant) {
        lastEvent = now
        unheardSince = nil
    }

    /// True if the event connection should start over. At most every ten
    /// minutes, for a camera that never sends events.
    mutating func polled(channel: Int, isMoving: Bool, at now: ContinuousClock.Instant) -> Bool {
        if !isMoving {
            moving.remove(channel)
        } else if moving.insert(channel).inserted, unheardSince == nil,
                  lastEvent.map({ now - $0 > .seconds(30) }) ?? true {
            unheardSince = now
        }
        guard let unheardSince, now - unheardSince >= .seconds(20),
              lastRestart.map({ now - $0 >= .seconds(600) }) ?? true else { return false }
        self.unheardSince = nil
        lastRestart = now
        return true
    }
}
