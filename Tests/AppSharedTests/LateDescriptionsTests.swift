import Foundation
import ReolinkAPI
import Synchronization
import Testing
@testable import AppShared

@Suite("Descriptions that come after their alert") struct LateDescriptionsTests {
    struct Offline: Error {}
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let store = EventDescriptions(file: nil, isOn: { true })
    let last = SavedDate()
    let asked = AskedDates()
    final class AskedDates: Sendable { let dates = Mutex<[Date]>([]) }
    final class SavedDate: Sendable { let date = Mutex<Date?>(nil) }
    var lastFetch: LateDescriptions.LastFetch {
        .init(get: { [last] in last.date.withLock { $0 } }, set: { [last] date in last.date.withLock { $0 = date } })
    }
    func event(_ text: String?, ago: TimeInterval, detection: String = "people") -> MotionEvent {
        MotionEvent(cameraID: UUID(), channel: 0, detection: detection, timestamp: now.addingTimeInterval(-ago), aiDescription: text)
    }
    func fetcher(_ pages: [[MotionEvent]], fails: Bool = false, isOn: @escaping @Sendable () -> Bool = { true }) -> LateDescriptions {
        LateDescriptions(store: store, isOn: isOn, lastFetch: lastFetch) { [asked] since, page in
            asked.dates.withLock { $0.append(since) }
            for events in pages { await page(events) }
            if fails { throw Offline() }
        }
    }
    @Test("every page is saved, and alerts without text are skipped") func pages() async {
        await fetcher([[event("Person walking on path", ago: 10), event(nil, ago: 20)], [event("Dog lying on a couch", ago: 30, detection: "dog_cat")]]).fetch(now: now)
        #expect(await store.all(now: now).map(\.text) == ["Person walking on path", "Dog lying on a couch"])
        #expect(await store.all(now: now).map(\.detection) == [.person, .pet])
        #expect(await store.all(now: now).map(\.cameraName) == ["Channel 1", "Channel 1"])
    }
    @Test("it asks for 30 days at first, then from ten minutes before the last time") func since() async {
        await fetcher([]).fetch(now: now)
        await fetcher([]).fetch(now: now.addingTimeInterval(3_600))
        #expect(asked.dates.withLock { $0 } == [now.addingTimeInterval(-30 * 86_400), now.addingTimeInterval(-600)])
    }
    @Test("after an error it keeps what came and asks from the same date again") func error() async {
        await fetcher([[event("Person walking on path", ago: 10)]], fails: true).fetch(now: now)
        await fetcher([]).fetch(now: now)
        #expect(await store.all(now: now).count == 1)
        #expect(asked.dates.withLock { Set($0) } == [now.addingTimeInterval(-30 * 86_400)])
    }
    @Test("while off it asks for nothing, and turned off halfway it doesn't count as fetched") func off() async {
        await fetcher([], isOn: { false }).fetch(now: now)
        #expect(asked.dates.withLock { $0 }.isEmpty)
        let answers = Mutex([true, false])
        await fetcher([], isOn: { answers.withLock { $0.removeFirst() } }).fetch(now: now)
        await fetcher([]).fetch(now: now)
        #expect(asked.dates.withLock { Set($0) } == [now.addingTimeInterval(-30 * 86_400)])
    }
    @Test("turned off and on again halfway, it asks for all 30 days the next time") func startsOver() async {
        let (reached, atPage) = AsyncStream<Void>.makeStream()
        let (deleted, release) = AsyncStream<Void>.makeStream()
        let slow = LateDescriptions(store: store, isOn: { true }, lastFetch: lastFetch) { [asked] since, _ in
            asked.dates.withLock { $0.append(since) }
            atPage.finish()
            for await _ in deleted {}
        }
        let first = Task { [now] in await slow.fetch(now: now) }
        for await _ in reached {}
        await slow.startOver()
        release.finish()
        await first.value
        await slow.fetch(now: now)
        #expect(asked.dates.withLock { $0 } == Array(repeating: now.addingTimeInterval(-30 * 86_400), count: 2))
    }
}
