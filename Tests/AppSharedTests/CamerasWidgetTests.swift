import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AppShared

/// Stands in for the App Group, whose real folder no test may touch. Deleted with the instance.
final class ThrowawayContainer: Sendable {
    let url = FileManager.default.temporaryDirectory.appending(path: "container-\(UUID().uuidString)")
    init() { try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
}

@Suite("Cameras widget") struct CamerasWidgetTests {
    typealias Snapshot = SharedContainer.LatestSnapshot
    let hub = UUID(), other = UUID(), files = FileManager.default
    let container = ThrowawayContainer()
    var folder: URL { container.url }

    func camera(_ name: String, _ channel: Int, of id: UUID? = nil) -> Snapshot {
        .init(cameraID: id ?? hub, channel: channel, cameraName: name, lastUpdated: .distantPast, imageRelativePath: nil, lastMotionAt: nil)
    }
    var all: [Snapshot] { ["Yard", "porch", "Garage", "Attic", "Drive", "Shed", "Zoo"].enumerated().map { camera($1, $0) } }

    // MARK: - Which cameras, and where

    @Test("none chosen: the first six by name. Chosen: in that order, without the ones that are gone") func chosen() {
        #expect(all.chosen([]).map(\.cameraName) == ["Attic", "Drive", "Garage", "porch", "Shed", "Yard"])
        #expect(all.chosen(["\(hub.uuidString)_ch4", "\(UUID().uuidString)_ch0", "\(hub.uuidString)_ch0"]).map(\.cameraName) == ["Drive", "Yard"])
        #expect(all.chosen(["\(UUID().uuidString)_ch0"]).isEmpty)
        #expect(all.chosen([all[4], all[0], all[4]].map(\.widgetID)).map(\.cameraName) == ["Drive", "Yard"])
        #expect(all.chosen(all.map(\.widgetID)).map(\.cameraName) == ["Yard", "porch", "Garage", "Attic", "Drive", "Shed"])
    }

    @Test("one chosen: that camera of its hub, or nothing once it is gone. None chosen: the first by name") func oneChosen() {
        let list = all + [camera("Aa", 0, of: other)]
        #expect(list.camera("\(hub.uuidString)_ch4")?.cameraName == "Drive")
        #expect(list.camera("\(hub.uuidString)_ch9") == nil)
        #expect(list.camera(nil)?.cameraName == "Aa")
        #expect([].camera(nil) == nil)
    }

    @Test("a choice from 0.10 names only the hub: always its lowest channel") func oldChoice() {
        for list in [all, all.reversed()] { #expect(list.camera(hub.uuidString)?.cameraName == "Yard") }
        #expect(all.camera(other.uuidString) == nil)
    }

    @Test("the control opens the chosen camera of a hub, and only the app without one") func opens() {
        #expect(OpenControlCameraIntent(cameraID: hub, channel: 4).target == .liveChannel(deviceID: hub, channelID: 4))
        #expect(OpenControlCameraIntent(cameraID: nil, channel: nil).target == nil)
    }

    @Test("cameras with the same name keep their places when a new picture changes the saved order") func sameName() {
        let two = [camera("Cam", 0), camera("Cam", 1), camera("Cam", 0, of: other)]
        #expect(two.sortedByName == Array(two.reversed()).sortedByName)
    }

    @Test("columns, wide and tall", arguments: [(1, 1, 1), (2, 2, 1), (3, 2, 1), (4, 2, 2), (5, 3, 2), (6, 3, 2)])
    func columns(count: Int, wide: Int, tall: Int) {
        #expect(Array(all.prefix(count)).widgetColumns(isTall: false) == wide && Array(all.prefix(count)).widgetColumns(isTall: true) == tall)
    }

    // MARK: - Pictures

    func jpeg(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let data = NSMutableData()
        let file = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(file, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(file))
        return data as Data
    }

    @Test("a large picture is read small, and a missing one is nil") func picture() throws {
        let file = folder.appending(path: "large.jpg")
        try jpeg(width: 3840, height: 2160).write(to: file)
        let small = try #require(SharedContainer.picture(at: file, longestSide: 700))
        #expect(small.width == 700 && small.height == 394)
        #expect(SharedContainer.picture(at: folder.appending(path: "none.jpg"), longestSide: 700) == nil)
    }

    // MARK: - Saving and forgetting

    @discardableResult
    func save(_ name: String, _ channel: Int, of id: UUID) throws -> Bool {
        try SharedContainer.saveSnapshot(Data(name.utf8), cameraID: id, channel: channel, cameraName: name, in: folder)
    }
    func motion(_ name: String, of id: UUID, at date: Date = .now) throws {
        try SharedContainer.appendMotionEvent(.init(
            id: UUID(), cameraID: id, channel: 0, cameraName: name, timestamp: date, aiTags: [], triggerFrameRelativePath: nil), in: folder)
    }
    var names: [String] { SharedContainer.readLatestSnapshots(in: folder).map(\.cameraName) }
    var events: [String] { SharedContainer.readRecentMotionEvents(in: folder).map(\.cameraName) }
    var pictures: [String] { get throws { try files.contentsOfDirectory(atPath: folder.appending(path: "snapshots").path).sorted() } }
    /// What the app does once a day with the cameras in its list.
    @discardableResult
    func forget(except listed: UUID..., inDays days: Double) -> Bool {
        SharedContainer.forgetCameras(except: Set(listed), now: .now + days * 24 * 60 * 60, in: folder)
    }

    @Test("a new picture replaces the camera's last one, and motion only changes its time") func saves() throws {
        #expect(try save("Porch", 0, of: hub) && save("Yard", 0, of: other) && save("Front", 0, of: hub))
        #expect(names == ["Yard", "Front"])
        let saved = try #require(SharedContainer.readLatestSnapshots(in: folder).last)
        #expect(saved.imageRelativePath == "\(hub.uuidString)_ch0.jpg")
        #expect(try Data(contentsOf: folder.appending(path: "snapshots/\(hub.uuidString)_ch0.jpg")) == Data("Front".utf8))

        let moment = Date(timeIntervalSince1970: 1_700_000_000)
        try SharedContainer.saveLastMotion(moment, cameraID: hub, channel: 0, in: folder)
        try SharedContainer.saveLastMotion(moment, cameraID: hub, channel: 5, in: folder)
        #expect(SharedContainer.readLatestSnapshots(in: folder).map(\.lastMotionAt) == [nil, moment])
        #expect(SharedContainer.readLatestSnapshots(in: folder).last?.lastUpdated == saved.lastUpdated)
        try save("Front", 0, of: hub)
        #expect(SharedContainer.readLatestSnapshots(in: folder).last?.lastMotionAt == moment)
    }

    @Test("a busy day is kept whole for the daily summary, and older alerts only as the newest 50") func keptAlerts() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func alerts(_ count: Int, hoursAgo hours: Double) -> [SharedContainer.RecentMotionEvent] {
            (0..<count).map { number in
                .init(
                    id: UUID(), cameraID: hub, channel: 0, cameraName: "Porch",
                    timestamp: now.addingTimeInterval(-hours * 60 * 60 - Double(number)), aiTags: [], triggerFrameRelativePath: nil)
            }
        }
        let twoDays = alerts(60, hoursAgo: 5) + alerts(60, hoursAgo: 40)
        #expect(SharedContainer.kept(twoDays + alerts(60, hoursAgo: 72), now: now) == twoDays)
        let old = alerts(60, hoursAgo: 72)
        #expect(SharedContainer.kept(old, now: now) == Array(old.prefix(50)))
        #expect(SharedContainer.kept(alerts(3_000, hoursAgo: 5), now: now).count == 2_000)
    }

    @Test("a camera removed here goes at once with its pictures and alerts, and nothing else does") func removed() throws {
        try save("Porch", 0, of: hub)
        try save("Yard", 0, of: other)
        try save("Garage", 1, of: hub)
        try motion("Porch", of: hub)
        try motion("Yard", of: other)
        try Data().write(to: folder.appending(path: "snapshots/notes.txt"))
        #expect(!SharedContainer.forgetCameras(in: folder))

        SharedContainer.cameraWasRemoved(hub)
        #expect(SharedContainer.forgetCameras(in: folder))
        #expect(names == ["Yard"])
        #expect(events == ["Yard"])
        #expect(try pictures == ["\(other.uuidString)_ch0.jpg", "notes.txt"].sorted())
        #expect(!SharedContainer.forgetCameras(in: folder))
    }

    @Test("a camera removed elsewhere goes once it was missing for 7 days, and one in the list stays") func removedElsewhere() throws {
        try save("Porch", 0, of: hub)
        try save("Yard", 0, of: other)
        try motion("Porch", of: hub)
        try motion("Yard", of: other)
        #expect(!forget(except: other, inDays: 0))
        #expect(!forget(except: other, inDays: 6.9))
        #expect(names == ["Porch", "Yard"])
        #expect(events == ["Yard", "Porch"])

        #expect(forget(except: other, inDays: 7.1))
        #expect(names == ["Yard"])
        #expect(events == ["Yard"])
        #expect(try pictures == ["\(other.uuidString)_ch0.jpg"])
        #expect(!forget(except: other, inDays: 365))
    }

    @Test("a camera that is missing for a moment keeps an old picture and old alerts") func missingForAMoment() throws {
        try save("Porch", 0, of: hub)
        try motion("Old", of: hub, at: .now - 8 * 24 * 60 * 60)
        #expect(!forget(inDays: 8))
        #expect(!forget(except: hub, inDays: 8))
        // The 7 days start over.
        #expect(!forget(inDays: 16))
        #expect(!forget(inDays: 22.9))
        #expect(names == ["Porch"])
        #expect(events == ["Old"])

        #expect(forget(inDays: 23.1))
        #expect(names.isEmpty && events.isEmpty)
        #expect(try pictures.isEmpty)
    }

    @Test("a clock that was ahead doesn't delete anything, or keep it for long") func wrongClock() throws {
        try save("Porch", 0, of: hub)
        #expect(!forget(inDays: 1000))
        #expect(!forget(inDays: 0))
        #expect(!forget(inDays: 6.9))
        #expect(forget(inDays: 7.1))
    }

    @Test("a picture without an entry goes, too, and an empty container is no problem") func leftovers() throws {
        #expect(!forget(except: other, inDays: 0))
        #expect(!SharedContainer.forgetCameras(except: [], in: nil))
        try save("Yard", 0, of: other)
        for id in [hub, other] { try Data().write(to: folder.appending(path: "snapshots/\(id.uuidString)_ch3.jpg")) }
        #expect(forget(except: other, inDays: 0))
        #expect(try pictures == ["\(other.uuidString)_ch0.jpg", "\(other.uuidString)_ch3.jpg"])
    }

    @Test("a picture or an alert that arrives after its camera was removed doesn't bring it back") func late() throws {
        SharedContainer.cameraWasRemoved(hub)
        #expect(try !save("Porch", 0, of: hub))
        try motion("Porch", of: hub)
        #expect(names.isEmpty && events.isEmpty)
        #expect(!files.fileExists(atPath: folder.appending(path: "snapshots").path))

        // Of all others they are saved, also when a list didn't have the camera.
        forget(inDays: 0)
        #expect(try save("Yard", 0, of: other))
        // Another device can bring one back.
        SharedContainer.camerasAreListed([hub, other])
        #expect(try save("Porch", 0, of: hub))
        try motion("Porch", of: hub)
        #expect(names == ["Yard", "Porch"] && events == ["Porch"])
    }

    @Test("pictures saved at the same moment, also while others are forgotten, all stay") func together() throws {
        DispatchQueue.concurrentPerform(iterations: 200) { [folder, other] i in
            if i % 4 == 0 {
                for now in [Date.now, .distantFuture] { SharedContainer.forgetCameras(except: [other], now: now, in: folder) }
            } else {
                // Every other picture is of a new camera, so there is always something to forget.
                _ = try? SharedContainer.saveSnapshot(
                    Data(), cameraID: i % 2 == 0 ? UUID() : other, channel: i, cameraName: "\(i)", in: folder)
            }
        }
        for now in [Date.now, .distantFuture] { SharedContainer.forgetCameras(except: [other], now: now, in: folder) }
        let odd = (0..<200).filter { $0 % 2 == 1 }
        #expect(Set(names) == Set(odd.map { "\($0)" }))
        #expect(try Set(pictures) == Set(odd.map { "\(other.uuidString)_ch\($0).jpg" }))
    }

    @Test("a list that can't be read is left alone, whoever comes") func unreadable() throws {
        try save("Yard", 0, of: other)
        try motion("Yard", of: other)
        let lists = ["LatestSnapshots.plist", "RecentMotionEvents.plist"].map { folder.appending(path: $0).path }
        for list in lists { try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: list) }

        #expect(throws: CocoaError.self) { try save("Porch", 0, of: hub) }
        #expect(throws: CocoaError.self) { try motion("Porch", of: hub) }
        #expect(throws: CocoaError.self) { try SharedContainer.saveLastMotion(.now, cameraID: other, channel: 0, in: folder) }
        #expect(!forget(inDays: 8))

        for list in lists { try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: list) }
        #expect(names == ["Yard"])
        #expect(events == ["Yard"])
        #expect(try pictures == ["\(other.uuidString)_ch0.jpg"])
    }

    @Test("a damaged list is replaced by the next picture") func damaged() throws {
        try save("Yard", 0, of: other)
        try Data("not a list".utf8).write(to: folder.appending(path: "LatestSnapshots.plist"))
        #expect(names.isEmpty)
        #expect(!forget(except: other, inDays: 8))
        try save("Yard", 0, of: other)
        #expect(names == ["Yard"])
    }
}
