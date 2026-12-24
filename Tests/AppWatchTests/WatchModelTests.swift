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
}
