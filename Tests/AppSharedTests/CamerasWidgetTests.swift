import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AppShared

/// Stands in for the App Group, whose real folder no test may touch. Deleted with the instance.
final class ThrowawayContainer {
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
        #expect(all.chosen(all.map(\.widgetID)).map(\.cameraName) == ["Yard", "porch", "Garage", "Attic", "Drive", "Shed"])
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
    func motion(_ name: String, of id: UUID) throws {
        try SharedContainer.appendMotionEvent(.init(
            id: UUID(), cameraID: id, channel: 0, cameraName: name, timestamp: .now, aiTags: [], triggerFrameRelativePath: nil), in: folder)
    }
    var names: [String] { SharedContainer.readLatestSnapshots(in: folder).map(\.cameraName) }
    var events: [String] { SharedContainer.readRecentMotionEvents(in: folder).map(\.cameraName) }
    var pictures: [String] { get throws { try files.contentsOfDirectory(atPath: folder.appending(path: "snapshots").path).sorted() } }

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

    @Test("a removed camera leaves the list and its pictures, and nothing else goes") func forgets() throws {
        try save("Porch", 0, of: hub)
        try save("Yard", 0, of: other)
        try save("Garage", 1, of: hub)
        try motion("Porch", of: hub)
        try motion("Yard", of: other)
        try Data().write(to: folder.appending(path: "snapshots/notes.txt"))

        #expect(SharedContainer.forgetCameras(except: [other], in: folder))
        #expect(names == ["Yard"])
        #expect(events == ["Yard"])
        #expect(try pictures == ["\(other.uuidString)_ch0.jpg", "notes.txt"].sorted())
        #expect(!SharedContainer.forgetCameras(except: [other], in: folder))
    }

    @Test("a picture without an entry goes, too, and an empty container is no problem") func leftovers() throws {
        #expect(!SharedContainer.forgetCameras(except: [other], in: folder))
        #expect(!SharedContainer.forgetCameras(except: [], in: nil))
        try save("Yard", 0, of: other)
        try Data().write(to: folder.appending(path: "snapshots/\(hub.uuidString)_ch3.jpg"))
        #expect(SharedContainer.forgetCameras(except: [other], in: folder))
        #expect(try pictures == ["\(other.uuidString)_ch0.jpg"])
    }

    @Test("a picture or an alert that arrives after its camera was removed doesn't bring it back") func late() throws {
        // The first look at the list comes before any picture.
        SharedContainer.forgetCameras(except: [hub, other], in: folder)
        try save("Yard", 0, of: other)
        SharedContainer.forgetCameras(except: [other], in: folder)
        #expect(try !save("Porch", 0, of: hub))
        try motion("Porch", of: hub)
        #expect(names == ["Yard"])
        #expect(events.isEmpty)
        #expect(try pictures == ["\(other.uuidString)_ch0.jpg"])

        // One that nobody has told us about yet is new, not removed.
        #expect(try save("Attic", 0, of: UUID()))
        // And one can come back: its removal couldn't be saved, or another device has it.
        SharedContainer.forgetCameras(except: [hub, other], in: folder)
        #expect(try save("Porch", 0, of: hub))
        #expect(Set(names) == ["Yard", "Porch"])
    }

    @Test("pictures saved at the same moment, also while others are forgotten, all stay") func together() throws {
        DispatchQueue.concurrentPerform(iterations: 200) { [folder, other] i in
            if i % 4 == 0 {
                SharedContainer.forgetCameras(except: [other], in: folder)
            } else {
                // Every other picture is of a new camera, so there is always something to forget.
                _ = try? SharedContainer.saveSnapshot(
                    Data(), cameraID: i % 2 == 0 ? UUID() : other, channel: i, cameraName: "\(i)", in: folder)
            }
        }
        SharedContainer.forgetCameras(except: [other], in: folder)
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
        #expect(!SharedContainer.forgetCameras(except: [other], in: folder))

        for list in lists { try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: list) }
        #expect(names == ["Yard"])
        #expect(events == ["Yard"])
        #expect(try pictures == ["\(other.uuidString)_ch0.jpg"])
    }

    @Test("a damaged list is replaced by the next picture") func damaged() throws {
        try save("Yard", 0, of: other)
        try Data("not a list".utf8).write(to: folder.appending(path: "LatestSnapshots.plist"))
        #expect(names.isEmpty)
        #expect(!SharedContainer.forgetCameras(except: [other], in: folder))
        try save("Yard", 0, of: other)
        #expect(names == ["Yard"])
    }
}
