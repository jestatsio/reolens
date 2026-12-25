import CoreSpotlight
import Foundation
import ReolinkAPI
import Synchronization
import Testing
@testable import AppShared

/// Never touches the real Spotlight.
private final class FakeSpotlight: SpotlightIndex {
    struct Failure: Error {}
    private struct State {
        var texts: [String: String] = ["from before": "An old text"]
        var log: [String] = []
        var fails = false
    }
    private let state = Mutex(State())
    var texts: [String] { state.withLock { $0.texts.values.sorted() } }
    var log: [String] { state.withLock { $0.log } }
    func setFails(_ fails: Bool) { state.withLock { $0.fails = fails } }

    private func change(_ entry: String, _ change: (inout [String: String]) -> Void) throws {
        try state.withLock {
            $0.log.append(entry)
            if $0.fails { throw Failure() }
            change(&$0.texts)
        }
    }
    func add(_ items: [EventSpotlight.Item]) async throws {
        try change("add \(items.count)") { texts in for item in items { texts[item.id] = item.text } }
    }
    func remove(_ ids: [String]) async throws {
        try change("remove \(ids.count)") { texts in for id in ids { texts[id] = nil } }
    }
    func removeAll() async throws { try change("remove all") { $0 = [:] } }
}

@Suite("Described alerts in Spotlight") struct EventSpotlightTests {
    private let porch = UUID(), gone = UUID(), now = Date(timeIntervalSince1970: 1_800_000_000)
    private let index = FakeSpotlight()

    /// What is saved, for a test to change.
    private final class Saved: Sendable {
        private let items = Mutex<[EventDescription]>([])
        func set(_ new: [EventDescription]) { items.withLock { $0 = new } }
        func add(_ new: EventDescription) { items.withLock { $0.append(new) } }
        var all: [EventDescription] { items.withLock { $0 } }
    }

    private func description(_ text: String, ago: TimeInterval, camera: UUID? = nil, channel: Int = 0) -> EventDescription {
        EventDescription(
            cameraID: camera ?? porch, channel: channel, cameraName: "Porch", detection: .person,
            time: now.addingTimeInterval(-ago), text: text)
    }

    @Test("it lists what is saved, and only passes on what has changed") func changes() async {
        let saved = Saved(), spotlight = EventSpotlight(saved: { saved.all }, index: index)
        saved.set([description("Person at the door", ago: 100), description("Person on the path", ago: 200)])
        await spotlight.list([porch])
        #expect(index.texts == ["Person at the door", "Person on the path"])
        await spotlight.update()
        saved.set([description("Person with a box", ago: 100), description("Dog on the lawn", ago: 5)])
        await spotlight.update()
        #expect(index.texts == ["Dog on the lawn", "Person with a box"])
        // What an earlier version or run left behind goes first.
        #expect(index.log == ["remove all", "add 2", "remove 1", "add 2"])
    }

    @Test("turning descriptions off removes everything, also what an earlier run listed") func off() async {
        let saved = Saved(), spotlight = EventSpotlight(saved: { saved.all }, index: index)
        // Not before the camera list was read.
        await spotlight.update()
        #expect(index.texts == ["An old text"])
        await spotlight.list([porch])
        #expect(index.texts.isEmpty)
        saved.set([description("Person at the door", ago: 100)])
        await spotlight.update()
        #expect(index.texts.count == 1)
        saved.set([])
        await spotlight.update()
        #expect(index.texts.isEmpty)
    }

    @Test("a camera that was removed isn't listed") func removedCamera() async {
        let saved = Saved(), spotlight = EventSpotlight(saved: { saved.all }, index: index)
        saved.set([description("Person at the door", ago: 100), description("Person at the gate", ago: 90, camera: gone)])
        await spotlight.list([porch, gone])
        #expect(index.texts.count == 2)
        await spotlight.list([porch])
        #expect(index.texts == ["Person at the door"])
    }

    @Test("after a failure it starts over, so nothing stays behind") func failure() async {
        let saved = Saved(), spotlight = EventSpotlight(saved: { saved.all }, index: index)
        saved.set([description("Person at the door", ago: 100)])
        await spotlight.list([porch])
        index.setFails(true)
        saved.set([])
        await spotlight.update()
        #expect(index.texts.count == 1)
        index.setFails(false)
        await spotlight.update()
        #expect(index.texts.isEmpty)
        #expect(index.log.last == "remove all")
    }

    @Test("changes that overlap end with everything") func overlap() async {
        let saved = Saved(), spotlight = EventSpotlight(saved: { saved.all }, index: index)
        await spotlight.list([porch])
        await withTaskGroup { group in
            for number in 0..<20 {
                let new = description("Person \(number)", ago: Double(number))
                group.addTask {
                    saved.add(new)
                    await spotlight.update()
                }
            }
        }
        await spotlight.update()
        #expect(index.texts.count == 20)
    }

    @Test("a chosen one opens its recording, or live video while it is new") func opening() {
        let id = EventSpotlight.Item(description("Person at the door", ago: 0, channel: 3)).id
        #expect(EventSpotlight.target(for: id, now: now.addingTimeInterval(59)) == .liveChannel(deviceID: porch, channelID: 3))
        #expect(EventSpotlight.target(for: id, now: now.addingTimeInterval(60)) == .recording(deviceID: porch, channelID: 3, at: now))
        for other in ["", "io.reolens.camera-detail", "\(porch)/x/person/1", "\(porch)/1/person"] {
            #expect(EventSpotlight.target(for: other, now: now) == nil)
        }
        // Handoff and the cameras have a type of their own.
        #expect(!EventSpotlight.handle(activity: NSUserActivity(activityType: CameraContinuity.cameraDetailActivityType)))
    }

    @Test("Spotlight gets the text, the camera and an end after 30 days, and no picture") func searchable() {
        let item = SystemSpotlight.searchable(.init(description("Person at the door", ago: 0)))
        #expect(item.attributeSet.title == "Person at the door")
        #expect(item.attributeSet.contentDescription?.hasPrefix("Porch, ") == true)
        #expect(item.attributeSet.keywords == ["Porch", "Person"])
        #expect(item.expirationDate == now.addingTimeInterval(30 * 86_400))
        #expect(item.attributeSet.thumbnailData == nil && item.attributeSet.thumbnailURL == nil)
    }
}
