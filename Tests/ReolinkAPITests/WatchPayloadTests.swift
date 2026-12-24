import Foundation
import Testing
@testable import ReolinkAPI

@Suite("Watch payload")
struct WatchPayloadTests {
    private func camera(_ name: String, picture: Data?) -> WatchPayload.Camera {
        .init(cameraID: UUID(), channel: 0, name: name, lastUpdated: Date(timeIntervalSince1970: 1), picture: picture)
    }

    @Test("Survives the trip")
    func roundTrip() throws {
        let sent = WatchPayload(
            cameras: [camera("Porch", picture: Data([1, 2, 3])), camera("Yard", picture: nil)],
            events: [.init(id: UUID(), cameraName: "Porch", date: Date(timeIntervalSince1970: 2), labels: ["Person"])])
        #expect(try WatchPayload(encoded: sent.encoded()) == sent)
    }

    @Test("Too many pictures: the last ones go, every camera stays")
    func staysUnderTheLimit() throws {
        let sent = WatchPayload(
            cameras: (1...16).map { camera("Camera \($0)", picture: Data(repeating: UInt8($0), count: 20_000)) }, events: [])
        let data = try sent.encoded()
        #expect(data.count <= WatchPayload.sizeLimit)
        let received = try WatchPayload(encoded: data)
        #expect(received.cameras.map(\.name) == sent.cameras.map(\.name))
        let kept = received.cameras.prefix { $0.picture != nil }.count
        #expect(kept == 9)
        #expect(received.cameras.dropFirst(kept).allSatisfy { $0.picture == nil })
    }

    @Test("Nothing but the listed fields is sent")
    func fields() throws {
        let sent = WatchPayload(
            cameras: [.init(cameraID: UUID(), channel: 0, name: "Porch", lastUpdated: Date(), lastMotionAt: Date(), picture: Data([1]))],
            events: [.init(id: UUID(), cameraName: "Porch", date: Date(), labels: ["Person"])])
        let plist = try #require(PropertyListSerialization.propertyList(from: sent.encoded(), format: nil) as? [String: [[String: Any]]])
        #expect(Set(plist.keys) == ["cameras", "events"])
        #expect(Set(try #require(plist["cameras"]?.first).keys) == ["cameraID", "channel", "name", "lastUpdated", "lastMotionAt", "picture"])
        #expect(Set(try #require(plist["events"]?.first).keys) == ["id", "cameraName", "date", "labels"])
    }
}
