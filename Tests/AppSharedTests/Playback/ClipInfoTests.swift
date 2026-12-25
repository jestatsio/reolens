import Foundation
import ReolinkAPI
import Testing
@testable import AppShared

private let start = Date(timeIntervalSince1970: 1_766_590_000)
private let door = CameraChannelKey(deviceID: UUID(), channel: 0, label: "Front Door")

/// As a camera answers. The sizes come only from there.
private func file(_ name: String = "clip", size: Int? = nil, width: Int? = nil, height: Int? = nil) throws -> SearchFile {
    let time = ["year": 2026, "mon": 12, "day": 24, "hour": 15, "min": 26, "sec": 0]
    var reply: [String: Any] = ["name": name, "StartTime": time, "EndTime": time]
    reply["size"] = size
    reply["width"] = width
    reply["height"] = height
    return try JSONDecoder().decode(SearchFile.self, from: JSONSerialization.data(withJSONObject: reply))
}

private func recording(
    _ id: String = "clip", high: SearchFile? = nil, low: SearchFile? = nil, seconds: TimeInterval? = 36,
    detections: [DetectionType] = [.motion, .person]
) throws -> PlayableRecording {
    // Nothing listens there, and nothing here waits for an answer.
    let url = try #require(URL(string: "http://127.0.0.1:9/cgi-bin/api.cgi?cmd=Download&source=Mp4Record%2Fclip.mp4&token=secret"))
    return PlayableRecording(
        id: id, displayName: "clip.mp4", cameraID: door.deviceID, cameraName: door.label, channel: door.channel,
        startDate: start, endDate: seconds.map { start.addingTimeInterval($0) }, detections: detections,
        highQuality: .init(url: url, file: high), lowQuality: low.map { PlayableRecording.Variant(url: url, file: $0) }, initialQuality: .high
    )
}

@Suite("What Info says about a clip")
struct ClipInfoTests {
    private let english = Locale(identifier: "en_US")

    private func rows(
        _ recording: PlayableRecording, _ quality: RecordingQuality = .high, storedOn: String = "Home Hub",
        isOnDevice: Bool = false, size: Int64? = nil, resolution: CGSize? = nil
    ) -> [(name: String, value: String)] {
        ClipInfo.rows(
            for: recording, quality: quality, storedOn: storedOn, isOnDevice: isOnDevice, size: size,
            resolution: resolution, locale: english
        )
    }

    @Test("all that is known, in this order")
    func all() throws {
        let clip = try recording(
            high: file(size: 42_000_000, width: 3840, height: 2160), low: file(size: 2_000_000, width: 640, height: 360)
        )
        let high = rows(clip)
        #expect(high.map { $0.name } == ["Camera", "Seen", "Length", "Quality", "Size", "Stored on"])
        #expect(high.map { $0.value } == ["Front Door", "Person", "36 seconds", "High, 3840 × 2160", "42 MB", "Home Hub"])
        #expect(rows(clip, .low).map { $0.value }.contains("Low, 640 × 360"))
        #expect(rows(clip, isOnDevice: true).last?.name == "On this device")
    }

    @Test("what isn't known is left out")
    func unknown() throws {
        let clip = try recording(high: file(size: 0, width: 0, height: 0), seconds: nil, detections: [])
        #expect(rows(clip, storedOn: "").map { $0.name } == ["Camera"])
        #expect(rows(clip, storedOn: "", size: 0, resolution: .zero).map { $0.name } == ["Camera"])
    }

    @Test("the video itself says what the list of clips didn't")
    func fromVideo() throws {
        let known = rows(try recording(), size: 5_000_000, resolution: CGSize(width: 2560, height: 1440)).map { $0.value }
        #expect(known.contains("High, 2560 × 1440"))
        #expect(known.contains("5 MB"))
    }

    @Test("the day and time under the camera's name")
    func when() throws {
        let zone = try #require(TimeZone(identifier: "UTC"))
        func text(daysLater days: Double) -> String {
            ClipInfo.when(start, now: start.addingTimeInterval(days * 86_400), locale: english, timeZone: zone)
                // Between the time and "PM" there is a narrow space.
                .replacing("\u{202F}", with: " ")
        }
        #expect(text(daysLater: 0) == "Today, 3:26 PM")
        #expect(text(daysLater: 1) == "Yesterday, 3:26 PM")
        #expect(text(daysLater: 9) == "Dec 24, 2025, 3:26 PM")
        #expect(ClipInfo.when(nil).isEmpty)
    }

    @Test("a clip that can't be decoded says nothing about its file")
    func failure() {
        let error = NSError(domain: "AVFoundationErrorDomain", code: -11_829, userInfo: [
            NSLocalizedDescriptionKey: "Cannot open Front_Door.mp4",
        ])
        #expect(!RecordingPlaybackEngine.message(for: error).contains("Front_Door"))
    }
}

@Suite("The clips before and after the open one")
struct ClipStripTests {
    private let day: [RecordingItem] = (0..<40).map {
        RecordingItem(ScopedRecording(
            file: SearchFile(name: "\($0)", StartTime: ReolinkTime(date: start), EndTime: ReolinkTime(date: start)),
            cameraKey: door
        ))
    }

    @Test("the open clip is in the middle, and nearer to an end at the start and end of the day", arguments: [
        (20, 18), (0, 0), (1, 0), (39, 35),
    ])
    func middle(open: Int, first: Int) {
        #expect(ClipStrip.around(day[open].id, in: day, count: 5) == Array(day[first..<(first + 5)]))
    }

    @Test("a short day shows all of it, and a clip that isn't there none")
    func edges() {
        let short = Array(day.prefix(3))
        #expect(ClipStrip.around(short[2].id, in: short) == short)
        #expect(ClipStrip.around("other", in: day).isEmpty)
        #expect(ClipStrip.around(day[0].id, in: []).isEmpty)
        #expect(ClipStrip.around(day[20].id, in: day).count == 25)
    }
}

@MainActor
@Suite("Windows of clips")
struct ClipWindowsTests {
    private func id(of scene: ReolensScene) -> String? {
        if case .clip(let id) = scene { id } else { nil }
    }

    @Test("a scene that is saved to disk says nothing about the clip")
    func saved() throws {
        let clip = try recording("\(door.deviceID):0:Mp4Record/clip.mp4")
        let json = String(decoding: try JSONEncoder().encode(ClipWindows().open(clip)), as: UTF8.self)
        for secret in ["token", "http", "source=", "127.0.0.1", "mp4", "Front", door.deviceID.uuidString] {
            #expect(!json.contains(secret))
        }
    }

    @Test("the same clip has one window, and is forgotten once that closes")
    func sameClip() throws {
        let windows = ClipWindows(), clip = try recording("one")
        let scene = windows.open(clip), first = try #require(id(of: scene))
        #expect(windows.open(clip) == scene)
        #expect(windows.recording(for: first) == clip)
        let other = windows.open(try recording("two")), second = try #require(id(of: other))
        #expect(other != scene)

        windows.close(first)
        #expect(windows.recording(for: first) == nil)
        #expect(windows.recording(for: second)?.id == "two")
        #expect(windows.open(clip) != scene)
    }

    @Test("a window from before the app was last opened has no clip")
    func unknown() {
        let windows = ClipWindows()
        #expect(windows.recording(for: UUID().uuidString) == nil)
        windows.close("other")
    }
}

@MainActor
@Suite("The clip that is open", .timeLimit(.minutes(1)))
struct ClipPlaybackTests {
    private final class Calls {
        var all: [String] = []
    }

    private func playback(_ calls: Calls) -> ClipPlayback {
        ClipPlayback { id, isPlaying in calls.all.append("\(id) \(isPlaying ? "on" : "off")") }
    }

    @Test("every clip counts as playing once and ends once, also when the strip changes it")
    func pairs() throws {
        let calls = Calls(), playback = playback(calls)
        playback.open(try recording("one"))
        playback.open(try recording("one"))
        #expect(calls.all == ["one on"])
        playback.open(try recording("two"))
        // The other way around, pictures would start to load in between.
        #expect(calls.all == ["one on", "two on", "one off"])
        playback.close()
        playback.close()
        #expect(calls.all == ["one on", "two on", "one off", "two off"])
        #expect(playback.engine == nil)
    }

    /// Plays from this device, so its Low clip has to be asked for.
    private func copy() throws -> PlayableRecording {
        let bookmark = RecordingBookmark(
            cameraID: door.deviceID, channel: 0, startEpoch: start.timeIntervalSince1970,
            endEpoch: start.timeIntervalSince1970 + 36, sourceFileName: "high"
        )
        return PlayableRecording(
            bookmark: bookmark, cameraName: door.label, url: URL(filePath: "/nowhere/\(UUID()).mp4"),
            file: try file("high"), low: try file("low")
        )
    }

    @Test("the camera is asked for Low once it is picked, and High stays if it doesn't answer")
    func lowOfCopy() async throws {
        let playback = playback(Calls()), low = try #require(URL(string: "http://127.0.0.1:9/low"))
        playback.open(try copy())
        await playback.choose(.low) { _ in nil }
        #expect(playback.engine?.currentQuality == .high)

        let asked = Calls()
        await playback.choose(.low) { file in
            asked.all.append(file.name)
            return low
        }
        #expect(playback.engine?.currentQuality == .low)
        #expect(playback.engine?.recording.lowQuality?.url == low)
        await playback.choose(.high) { _ in nil }
        await playback.choose(.low) { file in
            asked.all.append(file.name)
            return nil
        }
        #expect(playback.engine?.currentQuality == .low)
        #expect(asked.all == ["low"])
        playback.close()
    }

    @Test("an address that comes after the clip was closed is dropped")
    func lateAddress() async throws {
        let playback = playback(Calls()), low = try #require(URL(string: "http://127.0.0.1:9/low"))
        playback.open(try copy())
        await playback.choose(.low) { _ in
            playback.close()
            return low
        }
        #expect(playback.engine == nil)
    }
}
