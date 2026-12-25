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

private func bookmark(named name: String?, start time: Date = start) -> RecordingBookmark {
    RecordingBookmark(
        cameraID: door.deviceID, channel: 0, startEpoch: time.timeIntervalSince1970,
        endEpoch: time.timeIntervalSince1970 + 36, sourceFileName: name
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

    @Test("a bookmark belongs to a clip by its name, or by its exact start without one, never to a neighbor")
    func bookmarkOfClip() throws {
        let clip = try recording(high: file("high"))
        #expect(clip.isClip(of: bookmark(named: "high", start: start.addingTimeInterval(5))))
        #expect(!clip.isClip(of: bookmark(named: "neighbor")))
        #expect(clip.isClip(of: bookmark(named: nil)))
        #expect(!clip.isClip(of: bookmark(named: nil, start: start.addingTimeInterval(30))))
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

    @Test("the same clip from its day and from Bookmarks Only has one window")
    func dayAndBookmark() throws {
        let windows = ClipWindows(), onDay = try recording("day", high: file("high"))
        let bookmarked = bookmark(named: "high"), url = URL(filePath: "/nowhere.mp4")
        let scene = windows.open(onDay)
        #expect(windows.open(PlayableRecording(bookmark: bookmarked, cameraName: "Front Door", url: url)) == scene)
        #expect(windows.open(try recording("day", high: file("other"))) != scene)
        let first = try #require(id(of: scene))
        windows.close(first)
        #expect(windows.open(onDay) != scene)
    }

    @Test("a quality from the menu reaches the window that is open, and one from Settings doesn't")
    func chosenQuality() throws {
        let windows = ClipWindows()
        var clip = try recording("one")
        clip.isQualityChosen = true
        let first = try #require(id(of: windows.open(clip)))
        // A new window starts with it anyway.
        #expect(windows.choice(for: first) == nil)
        _ = windows.open(clip)
        #expect(windows.choice(for: first)?.number == 1)
        clip.isQualityChosen = false
        _ = windows.open(clip)
        #expect(windows.choice(for: first)?.number == 1)
        clip.isQualityChosen = true
        _ = windows.open(clip)
        #expect(windows.choice(for: first)?.number == 2)
    }

    @Test("the window of a clip keeps its own search for the Low one, and a second search ends")
    func lateLow() throws {
        let windows = ClipWindows()
        var clip = try recording("one")
        func search() -> Task<SearchFile?, Never> {
            Task {
                try? await Task.sleep(for: .seconds(3600))
                return nil
            }
        }
        let first = search(), second = search()
        defer { first.cancel() }
        clip.lateLow = first
        let window = try #require(id(of: windows.open(clip)))
        clip.lateLow = second
        _ = windows.open(clip)
        #expect(second.isCancelled)
        #expect(!first.isCancelled)
        #expect(windows.recording(for: window)?.lateLow == first)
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

    private func playback(_ calls: Calls, pauseHasLasted: @escaping @MainActor () async -> Void = {}) -> ClipPlayback {
        // A clip that has loaded in full counts no more, and this Mac can be that fast. With
        // `keepsClip: false` it never gets that far, and nothing goes into the clip cache.
        ClipPlayback(
            setPlaying: { id, isPlaying in calls.all.append("\(id) \(isPlaying ? "on" : "off")") },
            keepsClip: false,
            pauseHasLasted: pauseHasLasted
        )
    }

    /// Starts to play it from a camera that is there.
    private func openLongClip(in playback: ClipPlayback) async throws -> LoopbackCamera {
        let (camera, _) = try LoopbackCamera.serve(await MiddleOfARecordingTests.tenMinutes.value)
        let url = try #require(await camera.start())
        playback.open(PlayableRecording(
            id: "one", displayName: "", cameraID: UUID(), cameraName: "", channel: 0, startDate: nil, endDate: nil,
            highQuality: .init(url: url, file: nil), lowQuality: nil, initialQuality: .high
        ))
        await waitUntil { playback.engine?.status == .ready }
        return camera
    }

    @Test("every clip counts once and ends once, also when the strip changes it")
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

    @Test("a clip counts only while it loads or plays from the camera")
    func whatCounts() {
        typealias Engine = RecordingPlaybackEngine
        #expect(Engine.loadsFromCamera(status: .loading, isPlaying: false, isOnDevice: false))
        #expect(Engine.loadsFromCamera(status: .ready, isPlaying: true, isOnDevice: false))
        // Paused, or at its end.
        #expect(!Engine.loadsFromCamera(status: .ready, isPlaying: false, isOnDevice: false))
        #expect(!Engine.loadsFromCamera(status: .failed(""), isPlaying: true, isOnDevice: false))
        #expect(!Engine.loadsFromCamera(status: .idle, isPlaying: false, isOnDevice: false))
        #expect(!Engine.loadsFromCamera(status: .ready, isPlaying: true, isOnDevice: true))
        #expect(!Engine.loadsFromCamera(status: .loading, isPlaying: true, isOnDevice: true))
    }

    @Test("a pause ends the counting and playing on starts it, and closing a paused clip ends nothing twice")
    func pause() async throws {
        // Every pause counts at once here, also one that AVPlayer only reports in passing. So
        // this waits for what counts in the end, and not for how often that has changed.
        let calls = Calls(), playback = playback(calls), camera = try await openLongClip(in: playback)
        defer { camera.listener.cancel() }
        playback.engine?.player?.pause()
        await waitUntil { calls.all.last == "one off" }
        playback.engine?.player?.play()
        await waitUntil { calls.all.last == "one on" }
        playback.engine?.player?.pause()
        await waitUntil { calls.all.last == "one off" && playback.engine?.loadsFromCamera == false }
        #expect(!Task.isCancelled, "\(calls.all)")
        let before = calls.all
        playback.close()
        #expect(calls.all == before)
        #expect(before.enumerated().allSatisfy { $1 == ($0.isMultiple(of: 2) ? "one on" : "one off") })
    }

    @Test("a pause that is over at once ends no counting, so no picture loads beside the clip")
    func shortPause() async throws {
        var begun = 0, ended = 0
        let calls = Calls(), playback = playback(calls) {
            begun += 1
            // Until the clip plays on.
            try? await Task.sleep(for: .seconds(3600))
            ended += 1
        }
        let camera = try await openLongClip(in: playback)
        defer { camera.listener.cancel() }
        for pauses in 1...3 {
            playback.engine?.player?.pause()
            await waitUntil { begun >= pauses && begun > ended }
            playback.engine?.player?.play()
            await waitUntil { begun == ended }
        }
        #expect(calls.all == ["one on"])
        playback.close()
        #expect(calls.all == ["one on", "one off"])
    }

    @Test("a Low clip that is found while High plays can be chosen then, and nothing switches by itself")
    func lateLow() async throws {
        let answer = AsyncSignal(), low = try file("low"), playback = playback(Calls())
        var clip = try recording("one", high: file("high"))
        clip.lateLow = Task {
            await answer.wait()
            return low
        }
        playback.open(clip)
        #expect(playback.engine?.recording.lowOnCamera == nil)
        answer.release()
        await waitUntil { playback.engine?.recording.lowOnCamera != nil }
        #expect(playback.engine?.recording.lowOnCamera == low)
        #expect(playback.engine?.currentQuality == .high)
        #expect(playback.engine?.recording.availableQualities == [.high])
        playback.close()
    }

    @Test("the search for the Low clip ends when the clip closes, or when another one opens", arguments: [true, false])
    func lateLowEnds(closes: Bool) async throws {
        let playback = playback(Calls())
        var clip = try recording("one", high: file("high"))
        let search = Task<SearchFile?, Never> {
            try? await Task.sleep(for: .seconds(3600))
            return nil
        }
        clip.lateLow = search
        playback.open(clip)
        #expect(!search.isCancelled)
        if closes { playback.close() } else { playback.open(try recording("two")) }
        #expect(search.isCancelled)
        playback.close()
    }

    /// Plays from this device, until the file is gone.
    private func copy(file high: SearchFile?) throws -> (clip: PlayableRecording, url: URL) {
        let url = FileManager.default.temporaryDirectory.appending(path: "clip-\(UUID().uuidString).mp4")
        try Data("video".utf8).write(to: url)
        return (PlayableRecording(
            bookmark: bookmark(named: "high"), cameraName: door.label, url: url, file: high, low: try file("low")
        ), url)
    }

    @Test("the camera is asked for Low once it is picked, and High stays if it doesn't answer")
    func lowOfCopy() async throws {
        let calls = Calls(), playback = playback(calls), low = try #require(URL(string: "http://127.0.0.1:9/low"))
        let (clip, url) = try copy(file: file("high"))
        defer { try? FileManager.default.removeItem(at: url) }
        playback.open(clip)
        // It needs nothing from the camera.
        #expect(calls.all.isEmpty)
        let problem = await playback.choose(.low) { _ in
            #expect(playback.pending == .low)
            throw ClipProblem.notConnected
        }
        #expect(problem == ClipProblem.notConnected.text)
        #expect(playback.pending == nil)
        #expect(playback.engine?.currentQuality == .high)

        let asked = Calls()
        let answer: ClipPlayback.Address = { file in
            asked.all.append(file.name)
            return low
        }
        #expect(await playback.choose(.low, address: answer) == nil)
        #expect(playback.engine?.currentQuality == .low)
        #expect(playback.engine?.recording.lowQuality?.url == low)
        #expect(await playback.choose(.high, address: answer) == nil)
        #expect(await playback.choose(.low, address: answer) == nil)
        #expect(playback.engine?.currentQuality == .low)
        #expect(asked.all == ["low"])
        playback.close()
    }

    @Test("once the copy is gone, High comes from the camera: to switch, to try again, to save and to share")
    func highOfRemovedCopy() async throws {
        let address = try #require(URL(string: "http://127.0.0.1:9/clip"))
        let ways: [@MainActor (ClipPlayback, @escaping ClipPlayback.Address) async throws -> Void] = [
            { playback, answer in
                #expect(await playback.choose(.low, address: answer) == nil)
                #expect(await playback.choose(.high, address: answer) == nil)
                #expect(playback.engine?.currentQuality == .high)
            },
            { playback, answer in #expect(await playback.retry(address: answer) == nil) },
            { playback, answer in
                let clip = try await playback.prepare(.high, address: answer)
                #expect(clip.highQuality?.url == address)
            },
        ]
        for way in ways {
            let playback = playback(Calls()), asked = Calls(), (clip, url) = try copy(file: file("high"))
            playback.open(clip)
            try FileManager.default.removeItem(at: url)
            try await way(playback) { file in
                asked.all.append(file.name)
                return address
            }
            #expect(asked.all.last == "high")
            #expect(playback.engine?.recording.highQuality?.url == address)
            playback.close()
        }
    }

    @Test("Try Again shows that it loads while the camera is asked, and the error again if that fails")
    func retryShowsLoading() async throws {
        // Not a video, so it fails by itself.
        let playback = playback(Calls()), (clip, url) = try copy(file: file("high"))
        playback.open(clip)
        await waitUntil { if case .failed = playback.state { true } else { false } }
        let failure = playback.state
        try FileManager.default.removeItem(at: url)
        let problem = await playback.retry { _ in
            #expect(playback.state == .loading)
            throw ClipProblem.notConnected
        }
        #expect(problem != nil)
        #expect(playback.state == failure)
        playback.close()
    }

    @Test("a copy that is gone, and that no clip on the camera is known for, says so")
    func unknownRemovedCopy() async throws {
        let playback = playback(Calls()), (clip, url) = try copy(file: nil)
        playback.open(clip)
        try FileManager.default.removeItem(at: url)
        let problem = await playback.retry { _ in throw URLError(.timedOut) }
        #expect(problem == "This clip is no longer on this device.")
        await #expect(throws: ClipProblem.notOnDevice) {
            _ = try await playback.prepare(.high) { _ in throw URLError(.timedOut) }
        }
        playback.close()
    }

    @Test("an address or an error that comes after the clip was closed is dropped", arguments: [true, false])
    func lateAnswer(fails: Bool) async throws {
        let playback = playback(Calls()), (clip, url) = try copy(file: file("high"))
        defer { try? FileManager.default.removeItem(at: url) }
        playback.open(clip)
        let problem = await playback.choose(.low) { _ in
            playback.close()
            if fails { throw URLError(.timedOut) }
            return url
        }
        #expect(problem == nil)
        #expect(playback.engine == nil)
        #expect(playback.pending == nil)
    }

    @Test("what is known later about the same clip is added")
    func addNewer() throws {
        let low = try recording(high: file("high"), low: file("low")), (_, url) = try copy(file: nil)
        defer { try? FileManager.default.removeItem(at: url) }
        var old = PlayableRecording(bookmark: bookmark(named: "high"), cameraName: door.label, url: url)
        #expect(old.availableQualities == [.high])
        old.add(from: low)
        #expect(old.availableQualities == [.low, .high])
        #expect(old.lowQuality == low.lowQuality)
    }
}
