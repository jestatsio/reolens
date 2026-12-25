import CoreGraphics
import Foundation
import ImageIO
import ReolinkAPI
import Testing
import UniformTypeIdentifiers
@testable import AppShared

@Suite("What the iPhone sends to the Watch")
struct WatchPayloadBuilderTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let hub = CameraEntry(displayName: "Home Hub", host: "192.168.1.20", username: "admin-user", uid: "95270001ABCDEFGH")
    private let porch = CameraEntry(displayName: "cam.example.lan", host: "cam.example.lan", username: "viewer")

    private func shot(_ camera: UUID, _ channel: Int, _ name: String, motion hoursAgo: Double? = nil) -> SharedContainer.LatestSnapshot {
        .init(cameraID: camera, channel: channel, cameraName: name, lastUpdated: now.addingTimeInterval(-86_400),
              imageRelativePath: "x.jpg", lastMotionAt: hoursAgo.map { now.addingTimeInterval(-$0 * 3600) })
    }

    private func event(
        _ camera: UUID, _ name: String, channel: Int = 0, tags: [String], hoursAgo: Double
    ) -> SharedContainer.RecentMotionEvent {
        .init(id: UUID(), cameraID: camera, channel: channel, cameraName: name, timestamp: now.addingTimeInterval(-hoursAgo * 3600),
              aiTags: tags, triggerFrameRelativePath: nil)
    }

    private func make(
        connected: [UUID: [ChannelStatus]] = [:],
        previous: WatchPayload? = nil,
        snapshots: [SharedContainer.LatestSnapshot] = [],
        events: [SharedContainer.RecentMotionEvent] = []
    ) -> WatchPayload {
        WatchPayloadBuilder.make(cameras: [hub, porch], connected: connected, previous: previous,
                                 snapshots: snapshots, events: events, now: now) { _ in Data([7]) }
    }

    @Test("Passwords, addresses, user names and hardware ids never leave the iPhone")
    func nothingPrivate() throws {
        let payload = make(
            connected: [hub.id: [ChannelStatus(channel: 0, name: "Garage", online: 1, typeInfo: "RLC-810A", uid: "95270002HIJKLMNO")]],
            snapshots: [shot(hub.id, 0, "Garage"), shot(porch.id, 0, "cam.example.lan")],
            events: [event(porch.id, "CAM.example.lan", tags: ["people"], hoursAgo: 1)])
        let sent = String(decoding: try payload.encoded(), as: UTF8.self).lowercased()
        for text in ["192.168.1.20", "cam.example.lan", "admin-user", "viewer", "95270001abcdefgh", "95270002hijklmno"] {
            #expect(!sent.contains(text))
        }
        // A camera added without a name is named after its address.
        #expect(Set(payload.cameras.map(\.name)) == ["Garage", "Camera 1"])
        #expect(payload.events.map(\.cameraName) == ["Camera 1"])
    }

    @Test("An address from before the camera moved is hidden too")
    func oldAddress() {
        let payload = make(snapshots: [shot(hub.id, 1, "Shed (10.0.0.7)")])
        #expect(payload.cameras.map(\.name) == ["Camera 2"])
    }

    @Test("A hub's battery camera is listed before it has a picture")
    func batteryCamera() {
        let payload = make(
            connected: [hub.id: [ChannelStatus(channel: 0, name: "Garage", online: 1, typeInfo: nil),
                                 ChannelStatus(channel: 1, name: "Gate", online: 1, typeInfo: nil)]],
            snapshots: [shot(hub.id, 0, "Garage")])
        #expect(payload.cameras.map(\.name) == ["Garage", "Gate"])
        #expect(payload.cameras.map(\.picture) == [Data([7]), nil])
    }

    @Test("Without a connection, cameras already on the Watch stay")
    func offline() {
        let gate = WatchPayload.Camera(cameraID: hub.id, channel: 1, name: "Gate")
        let deleted = WatchPayload.Camera(cameraID: UUID(), channel: 0, name: "Shed")
        let payload = make(previous: WatchPayload(cameras: [gate, deleted], events: []), snapshots: [shot(hub.id, 0, "Garage")])
        #expect(payload.cameras.map(\.name) == ["Garage", "Gate"])
    }

    @Test("Removed cameras and channels are left out, even if their files are still here")
    func removed() {
        let payload = make(
            connected: [hub.id: [ChannelStatus(channel: 0, name: "Garage", online: 1, typeInfo: nil)]],
            snapshots: [shot(hub.id, 0, "Garage"), shot(hub.id, 5, "Old"), shot(UUID(), 0, "Shed")],
            events: [event(UUID(), "Shed", tags: [], hoursAgo: 1)])
        #expect(payload.cameras.map(\.name) == ["Garage"])
        #expect(payload.events.isEmpty)
    }

    @Test("Most recent activity first, and only the last 24 hours of events, in words")
    func order() {
        let payload = make(
            snapshots: [shot(hub.id, 0, "Quiet"), shot(hub.id, 1, "Busy", motion: 1), shot(hub.id, 2, "Earlier", motion: 3)],
            events: [event(hub.id, "Busy", channel: 1, tags: ["people", "dog_cat"], hoursAgo: 1), event(hub.id, "Busy", channel: 1, tags: ["motion"], hoursAgo: 25)])
        #expect(payload.cameras.map(\.name) == ["Busy", "Earlier", "Quiet"])
        #expect(payload.events.map(\.labels) == [["Person", "Animal"]])
    }

    @Test("A busy day sends only the newest 50 events")
    func busyDay() {
        let day = (1...60).map { event(hub.id, "Busy", tags: ["people"], hoursAgo: Double($0) / 10) }
        #expect(make(events: day.reversed()).events.map(\.id) == day.prefix(50).map(\.id))
    }

    @Test("An event has the same camera name as the list")
    func oneName() {
        let payload = make(
            connected: [porch.id: [ChannelStatus(channel: 0, name: "Front Door", online: 1, typeInfo: nil)]],
            events: [event(porch.id, "E1 Pro", tags: ["people"], hoursAgo: 1)])
        #expect(payload.cameras.map(\.name) == ["Front Door"])
        #expect(payload.events.map(\.cameraName) == ["Front Door"])
        #expect(payload.events.map(\.camera) == payload.cameras.map(\.id))
    }

    @Test("An alert that a Mac sent counts as activity")
    func relayedAlert() {
        let payload = make(
            snapshots: [shot(hub.id, 0, "Quiet"), shot(porch.id, 0, "Front")],
            events: [event(porch.id, "Front", tags: ["Person"], hoursAgo: 2)])
        #expect(payload.cameras.map(\.name) == ["Front", "Quiet"])
        #expect(payload.cameras.first?.lastMotionAt == now.addingTimeInterval(-7200))
    }

    @Test("A host of one plain word hides only a camera with that name")
    func plainHost() {
        let entry = CameraEntry(displayName: "hub", host: "hub", username: "admin")
        let payload = WatchPayloadBuilder.make(
            cameras: [entry], connected: [:], previous: nil,
            snapshots: [shot(entry.id, 0, "hub"), shot(entry.id, 1, "Hubert's Room")], events: [], now: now) { _ in nil }
        #expect(payload.cameras.map(\.name) == ["Camera 1", "Hubert's Room"])
    }

    @Test("A saved picture is named after the camera, not after its hub")
    @MainActor func pictureName() {
        func name(_ channel: String?) -> String {
            CameraPreviewPrefetcher.name(of: ChannelStatus(channel: 0, name: channel, online: 1, typeInfo: "RLC"), on: hub)
        }
        #expect(name("Garage") == "Garage")
        #expect(name(" ") == "Home Hub")
        #expect(name(nil) == "Home Hub")
    }

    @Test("Pictures are made small")
    func shrink() throws {
        let small = try #require(WatchPayloadBuilder.shrink(try jpeg(width: 1920, height: 1080)))
        let image = try #require(CGImageSourceCreateWithData(small as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        #expect(image.width == 320)
        #expect(image.height == 180)
        #expect(WatchPayloadBuilder.shrink(Data("junk".utf8)) == nil)
    }

    private func jpeg(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
