import Foundation
import ReolinkAPI
import Testing
@testable import AppWatch

@Suite("What the Watch shows")
@MainActor
struct WatchModelTests {
    private let camera = WatchPayload.Camera(cameraID: UUID(), channel: 0, name: "Porch")

    @Test("Each delivery replaces the one before, so a removed camera disappears")
    func replaces() throws {
        let model = WatchModel()
        #expect(model.payload == nil)
        model.apply(try WatchPayload(cameras: [camera], events: []).encoded())
        #expect(model.payload?.cameras.map(\.name) == ["Porch"])
        model.apply(try WatchPayload(cameras: [], events: []).encoded())
        #expect(model.payload?.cameras.isEmpty == true)
    }

    @Test("Unreadable or missing data keeps what is on screen")
    func keepsLastGood() throws {
        let model = WatchModel()
        model.apply(try WatchPayload(cameras: [camera], events: []).encoded())
        model.apply(Data("junk".utf8))
        model.apply(nil)
        #expect(model.payload?.cameras.count == 1)
    }

    @Test("Events older than 24 hours are hidden, even if the iPhone sent nothing since")
    func recentEvents() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func event(_ name: String, hoursAgo: Double) -> WatchPayload.Event {
            .init(id: UUID(), cameraName: name, date: now.addingTimeInterval(-hoursAgo * 3600), labels: [])
        }
        let model = WatchModel()
        model.apply(try WatchPayload(cameras: [], events: [
            event("Old", hoursAgo: 25), event("Garage", hoursAgo: 5), event("Porch", hoursAgo: 1),
        ]).encoded())
        #expect(model.recentEvents(now: now).map(\.cameraName) == ["Porch", "Garage"])
    }

    @Test("A camera says what it saw last, by its own events only")
    func lastSeen() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        // Two hubs can both have a "Porch".
        let mine = WatchPayload.Camera(cameraID: UUID(), channel: 1, name: "Porch", lastMotionAt: ago(2))
        let other = WatchPayload.Camera(cameraID: UUID(), channel: 1, name: "Porch", lastMotionAt: ago(180))
        let model = WatchModel()
        model.apply(try WatchPayload(cameras: [mine, other, camera], events: [
            .init(id: UUID(), camera: mine.id, cameraName: "Porch", date: ago(2), labels: ["Motion", "Person"]),
        ]).encoded())
        #expect(model.lastSeen(by: mine, now: now)?.hasPrefix("Person, 2") == true)
        #expect(model.lastSeen(by: mine, now: ago(1.5)) == "Person, now")
        #expect(model.lastSeen(by: other, now: now)?.hasPrefix("Motion, 3") == true)
        #expect(model.lastSeen(by: camera, now: now) == nil)
    }

    @Test("An event is named after what was seen, with its symbol")
    func eventTitle() {
        func event(_ labels: [String]) -> WatchPayload.Event { .init(id: UUID(), cameraName: "Porch", date: Date(), labels: labels) }
        #expect(event([]).title == "Motion")
        #expect(event(["Motion", "Animal", "Person"]).title == "Animal, Person")
        #expect(event(["Motion", "Person"]).systemImage == DetectionType.person.systemImage)
        #expect(event(["Something new"]).systemImage == DetectionType.motion.systemImage)
    }
}
