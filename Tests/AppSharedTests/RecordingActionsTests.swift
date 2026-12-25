import Foundation
import ReolinkAPI
import Testing
@testable import AppShared

@MainActor
@Suite("Playing and removing bookmarks", .ownRecordingFolder, .timeLimit(.minutes(1)))
struct RecordingActionsTests {
    private let door = CameraChannelKey(deviceID: UUID(), channel: 0, label: "Front Door")
    private let start = Date(timeIntervalSince1970: 1_763_467_200)

    private func file(_ name: String) -> SearchFile {
        SearchFile(name: name, StartTime: ReolinkTime(date: start), EndTime: ReolinkTime(date: start.addingTimeInterval(30)))
    }

    /// Saved, and named after its High clip.
    private func savedBookmark(_ name: String? = "high") throws -> RecordingBookmark {
        let bookmark = RecordingBookmark(
            cameraID: door.deviceID, channel: 0, startEpoch: start.timeIntervalSince1970,
            endEpoch: start.timeIntervalSince1970 + 30, sourceFileName: name
        )
        try RecordingBookmarkStore.add(bookmark)
        return bookmark
    }

    private func saveClip(of bookmark: RecordingBookmark) throws {
        try Data("\0\0\0 ftyp video".utf8).write(to: BookmarkAutoDownloader.localFileURL(for: bookmark))
    }

    private func loaded(_ actions: RecordingActions = RecordingActions(opensWindows: false)) async -> RecordingActions {
        await actions.loadBookmarks(of: [door.deviceID])
        return actions
    }

    /// It never connects, because nothing here asks it for an address.
    private func session() -> CameraSession {
        let entry = CameraEntry(id: door.deviceID, displayName: "Front Door", host: "127.0.0.1", username: "admin")
        return CameraSession(entry: entry, credentials: CameraCredentials(
            host: entry.host, port: entry.port, username: entry.username, password: "x", useHTTPS: false))
    }

    private func camera(
        _ session: CameraSession?, files: [SearchFile] = [], day: Date? = nil, details: [SearchFile.ID: ClipDetails] = [:]
    ) -> RecordingActions.Camera {
        RecordingActions.Camera(session: session, files: files, loadedDay: day, details: details, name: "Front Door")
    }

    private func clip(_ file: SearchFile, _ details: ClipDetails = ClipDetails()) -> RecordingItem {
        RecordingItem(ScopedRecording(file: file, cameraKey: door), details: details, isBookmarked: true)
    }

    // MARK: - Playing

    @Test("a bookmark's copy on this device plays first, for the bookmark and for its clip")
    func copyFirst() async throws {
        let bookmark = try savedBookmark(), file = file("high"), session = session()
        let actions = await loaded(), camera = camera(session, files: [file], day: start)
        let items = [RecordingItem(bookmark, camera: door), clip(file)]
        for item in items { #expect(actions.source(of: item, camera: camera) == .camera(file, ClipDetails())) }
        try saveClip(of: bookmark)
        for item in items { #expect(actions.source(of: item, camera: camera) == .copy(bookmark)) }
    }

    @Test("the copy plays without the camera")
    func offline() async throws {
        let bookmark = try savedBookmark()
        try saveClip(of: bookmark)
        let actions = await loaded()
        actions.play(RecordingItem(bookmark, camera: door), in: .low, camera: camera(nil))
        await waitUntil { actions.nowPlaying != nil }
        #expect(actions.nowPlaying?.highQuality?.url == BookmarkAutoDownloader.localFileURL(for: bookmark))
    }

    @Test("Low is known from the bookmark's clip, and comes from the camera, or else the copy plays")
    func low() async throws {
        let bookmark = try savedBookmark(), high = file("high"), details = ClipDetails(low: file("low"))
        try saveClip(of: bookmark)
        let actions = await loaded(), item = RecordingItem(bookmark, camera: door), session = session()
        let connected = camera(session, files: [high], day: start, details: [high.id: details])
        #expect(RecordingActions.hasLow(bookmark, camera: connected))
        #expect(!RecordingActions.hasLow(bookmark, camera: camera(session, files: [high], day: start)))
        #expect(actions.source(of: item, camera: connected, prefersCopy: false) == .camera(high, details))
        #expect(actions.source(of: item, camera: camera(nil), prefersCopy: false) == .copy(bookmark))
    }

    @Test("the copy keeps the ID of its picture, and knows the camera's Low clip", arguments: [true, false])
    func copyInStrip(fromBookmark: Bool) async throws {
        let bookmark = try savedBookmark(), high = file("high"), low = file("low"), details = ClipDetails(low: file("low"))
        try saveClip(of: bookmark)
        let actions = await loaded()
        let item = fromBookmark ? RecordingItem(bookmark, camera: door) : clip(high, details)
        actions.play(item, in: .high, camera: camera(session(), files: [high], day: start, details: [high.id: details]))
        await waitUntil { actions.nowPlaying != nil }
        let playing = try #require(actions.nowPlaying)
        #expect(playing.id == item.id)
        #expect(playing.availableQualities == [.high])
        #expect(playing.lowOnCamera == low)
        #expect(playing.highQuality?.url == BookmarkAutoDownloader.localFileURL(for: bookmark))
    }

    @Test("a bookmark that is removed in the clip's own window goes from the grid, too")
    func removedElsewhere() async throws {
        let bookmark = try savedBookmark(), grid = await loaded()
        let window = await loaded(RecordingActions(removeBookmark: { bookmark in
            (try? RecordingBookmarkStore.remove(id: bookmark.id, cameraID: bookmark.cameraID)) != nil
        }))
        #expect(grid.bookmarks == [bookmark])
        window.remove([bookmark])
        await waitUntil { grid.bookmarks.isEmpty }
        #expect(grid.bookmarks.isEmpty)
    }

    /// Answers for the clip "slow" only once `answer` is released.
    private func slowCamera(
        _ answer: AsyncSignal, asked: AsyncSignal, fails: Bool = false, opensWindows: Bool = false
    ) -> RecordingActions {
        RecordingActions(address: { file, _ in
            if file.name == "slow" {
                asked.release()
                await answer.wait()
                if fails { throw URLError(.timedOut) }
            }
            return URL(filePath: "/\(file.name)")
        }, opensWindows: opensWindows)
    }

    /// Long enough for a clip whose address has come to show up.
    private func settle() async { for _ in 0..<50 { await Task.yield() } }

    @Test("on iPhone and iPad the last clip that was chosen wins, and the one before says nothing", arguments: [true, false])
    func lastClipWins(fails: Bool) async {
        let answer = AsyncSignal(), asked = AsyncSignal(), camera = camera(session())
        let actions = slowCamera(answer, asked: asked, fails: fails)
        actions.play(clip(file("slow")), in: .high, camera: camera)
        await asked.wait()
        let fast = clip(file("fast"))
        actions.play(fast, in: .high, camera: camera)
        await waitUntil { actions.nowPlaying != nil }
        answer.release()
        await settle()
        #expect(actions.nowPlaying?.id == fast.id)
        #expect(actions.message == nil)
    }

    @Test("nothing opens or complains once the screen has gone", arguments: [true, false], [true, false])
    func goneScreen(fails: Bool, opensWindows: Bool) async {
        let answer = AsyncSignal(), asked = AsyncSignal()
        let actions = slowCamera(answer, asked: asked, fails: fails, opensWindows: opensWindows)
        actions.play(clip(file("slow")), in: .high, camera: camera(session()))
        await asked.wait()
        if opensWindows {
            actions.play(clip(file("fast")), in: .high, camera: camera(session()))
            await waitUntil { !actions.forWindows.isEmpty }
        }
        actions.cancelPlaying()
        answer.release()
        await settle()
        #expect(actions.nowPlaying == nil)
        #expect(actions.forWindows.isEmpty)
        #expect(actions.message == nil)
    }

    @Test("with windows every clip opens, also one that the camera answers for after a newer one")
    func sideBySide() async {
        let answer = AsyncSignal(), asked = AsyncSignal(), camera = camera(session())
        let actions = slowCamera(answer, asked: asked, opensWindows: true)
        let slow = clip(file("slow")), fast = clip(file("fast"))
        actions.play(slow, in: .high, camera: camera)
        await asked.wait()
        actions.play(fast, in: .high, camera: camera)
        await waitUntil { !actions.forWindows.isEmpty }
        answer.release()
        await waitUntil { actions.forWindows.count == 2 }
        #expect(actions.takeForWindows().map(\.id) == [fast.id, slow.id])
        #expect(actions.forWindows.isEmpty)
        #expect(actions.nowPlaying == nil)
    }

    @Test("the same clip again is a change, also when the view didn't see that the first was taken")
    func sameClipTwice() async {
        let actions = slowCamera(AsyncSignal(), asked: AsyncSignal(), opensWindows: true)
        let item = clip(file("fast")), camera = camera(session())
        actions.play(item, in: .high, camera: camera)
        await waitUntil { !actions.forWindows.isEmpty }
        let first = actions.forWindows, taken = actions.takeForWindows()
        actions.play(item, in: .high, camera: camera)
        await waitUntil { !actions.forWindows.isEmpty }
        #expect(actions.forWindows != first)
        #expect(actions.takeForWindows() == taken)
    }

    // MARK: - The Low clip

    /// Ends only when it is canceled, which happens once the camera has answered.
    // safe: the only error is the cancellation.
    private static func never() async { try? await Task.sleep(for: .seconds(3600)) }

    /// Plays from the camera, and asks `find` for the Low clip.
    private func lowActions(
        limit: @escaping @MainActor () async -> Void = RecordingActionsTests.never,
        find: @escaping @MainActor (SearchFile) async -> SearchFile?
    ) -> RecordingActions {
        RecordingActions(
            address: { file, _ in URL(filePath: "/\(file.name)") }, findLow: { file, _, _ in await find(file) },
            lowTakesTooLong: limit, openingTakesLong: {}, opensWindows: false
        )
    }

    @Test("a clip whose Low one isn't known is asked for it, also when only a bookmark knows the clip", arguments: [true, false])
    func findsLow(fromBookmark: Bool) async throws {
        var asked: [SearchFile] = []
        let low = file("low"), bookmark = try savedBookmark()
        let actions = await loaded(lowActions { file in
            asked.append(file)
            return low
        })
        let item = fromBookmark ? RecordingItem(bookmark, camera: door) : clip(file("high"))
        actions.play(item, in: .low, camera: camera(session()))
        await waitUntil { actions.nowPlaying != nil }
        let playing = try #require(actions.nowPlaying)
        #expect(playing.id == item.id)
        #expect(playing.initialQuality == .low)
        #expect(playing.lowQuality?.file == low)
        #expect(playing.highQuality?.file?.name == "high")
        // Only around this clip.
        #expect(asked.map(\.name) == ["high"])
        #expect(asked.first?.startDate == start)
        #expect(asked.first?.endDate == start.addingTimeInterval(30))
    }

    @Test("High plays when there is no Low clip, or when finding it takes too long", arguments: [true, false])
    func highInstead(tooLong: Bool) async throws {
        let answer = AsyncSignal()
        let actions = lowActions(limit: { if !tooLong { await Self.never() } }) { _ in
            if tooLong { await answer.wait() }
            return nil
        }
        actions.play(clip(file("high")), in: .low, camera: camera(session()))
        await waitUntil { actions.nowPlaying != nil }
        #expect(actions.nowPlaying?.initialQuality == .high)
        #expect(actions.nowPlaying?.availableQualities == [.high])
        #expect((actions.nowPlaying?.lateLow != nil) == tooLong)
        answer.release()
    }

    @Test("a search for the Low clip that takes too long goes on for the clip that is open")
    func lateLow() async throws {
        let answer = AsyncSignal(), low = file("low")
        let actions = lowActions(limit: {}) { _ in
            await answer.wait()
            return low
        }
        actions.play(clip(file("high")), in: .low, camera: camera(session()))
        await waitUntil { actions.nowPlaying != nil }
        let search = try #require(actions.nowPlaying?.lateLow)
        #expect(!search.isCancelled)
        answer.release()
        #expect(await search.value == low)
    }

    @Test("a search for the Low clip ends when another clip opens in its place")
    func lateLowReplaced() async throws {
        let actions = lowActions(limit: {}) { _ in
            await Self.never()
            return nil
        }
        actions.play(clip(file("one")), in: .low, camera: camera(session()))
        await waitUntil { actions.nowPlaying != nil }
        let search = try #require(actions.nowPlaying?.lateLow)
        actions.play(clip(file("two")), in: .high, camera: camera(session()))
        await waitUntil { actions.nowPlaying?.displayName == "two" }
        #expect(search.isCancelled)
    }

    @Test("nobody is asked for a Low clip when High was chosen, or when it is known that there is none")
    func noLookup() async throws {
        let high = file("high")
        let actions = lowActions { _ in
            Issue.record("asked")
            return nil
        }
        actions.play(clip(high), in: .high, camera: camera(session()))
        await waitUntil { actions.nowPlaying != nil }
        actions.nowPlaying = nil
        actions.play(
            clip(high), in: .low, camera: camera(session(), files: [high], day: start, details: [high.id: ClipDetails()])
        )
        await waitUntil { actions.nowPlaying != nil }
        #expect(actions.nowPlaying?.initialQuality == .high)
    }

    // MARK: - Opening

    @Test("says that a clip is being opened when that takes a while, until it is there or the screen goes", arguments: [true, false])
    func opening(opens: Bool) async {
        let answer = AsyncSignal(), pause = AsyncSignal()
        let actions = RecordingActions(address: { file, _ in
            await answer.wait()
            return URL(filePath: "/\(file.name)")
        }, openingTakesLong: { await pause.wait() }, opensWindows: false)
        actions.play(clip(file("high")), in: .high, camera: camera(session()))
        await settle()
        #expect(actions.message == nil)
        pause.release()
        await waitUntil { actions.message != nil }
        #expect(actions.message == "Opening…")
        if opens {
            answer.release()
            await waitUntil { actions.nowPlaying != nil }
            await waitUntil { actions.message == nil }
        } else {
            actions.cancelPlaying()
            #expect(actions.message == nil)
            answer.release()
        }
    }

    @Test("a clip that opens at once says nothing, and another message stays")
    func opensAtOnce() async {
        let pause = AsyncSignal(), answer = AsyncSignal()
        let actions = RecordingActions(address: { file, _ in
            if file.name == "slow" { await answer.wait() }
            return URL(filePath: "/\(file.name)")
        }, openingTakesLong: { await pause.wait() }, opensWindows: false)
        actions.play(clip(file("fast")), in: .high, camera: camera(session()))
        await waitUntil { actions.nowPlaying != nil }
        pause.release()
        await settle()
        #expect(actions.message == nil)

        actions.say("Saved.", stays: true)
        actions.play(clip(file("slow")), in: .high, camera: camera(session()))
        await settle()
        #expect(actions.message == "Saved.")
        answer.release()
        await settle()
        #expect(actions.message == "Saved.")
    }

    @Test("only a quality from the menu counts as chosen")
    func chosenQuality() async throws {
        let actions = RecordingActions(address: { file, _ in URL(filePath: "/\(file.name)") }, opensWindows: false)
        let camera = camera(session())
        let item = clip(file("high"), ClipDetails(low: file("low")))
        actions.play(item, in: .low, camera: camera)
        await waitUntil { actions.nowPlaying != nil }
        #expect(actions.nowPlaying?.isQualityChosen == false)
        actions.nowPlaying = nil
        actions.perform(.play(.low), on: item, camera: camera)
        await waitUntil { actions.nowPlaying != nil }
        #expect(actions.nowPlaying?.isQualityChosen == true)
        #expect(actions.nowPlaying?.initialQuality == .low)
    }

    @Test("without a copy it says why nothing plays")
    func nothing() async throws {
        let bookmark = try savedBookmark(), item = RecordingItem(bookmark, camera: door)
        let actions = await loaded(), session = session()
        #expect(actions.source(of: item, camera: camera(session)) == .named("high", bookmark))
        #expect(actions.source(of: item, camera: camera(session, files: [file("other")], day: start))
            == .nothing("This recording is no longer on the camera."))
        #expect(actions.source(of: item, camera: camera(nil))
            == .nothing("Camera not connected — open it once, then try again."))
    }

    @Test("a clip can be shared once its download has ended")
    func shareable() async throws {
        let bookmark = try savedBookmark(), item = RecordingItem(bookmark, camera: door)
        let actions = await loaded()
        #expect(actions.shareable(item, in: []) == nil)
        actions.clipSaved(bookmark.id)
        #expect(actions.shareable(item, in: []) != nil)
        // Also when it was there from the start.
        try saveClip(of: bookmark)
        #expect(await loaded().shareable(item, in: []) != nil)
    }

    // MARK: - Removing

    @Test("a refresh during a removal doesn't bring the bookmark back, and after a failed one it is there once", arguments: [true, false])
    func removing(succeeds: Bool) async throws {
        let bookmark = try savedBookmark(), answer = AsyncSignal()
        let actions = await loaded(RecordingActions(removeBookmark: { _ in
            await answer.wait()
            return succeeds
        }))
        #expect(actions.bookmarks == [bookmark])
        actions.remove([bookmark])
        #expect(actions.bookmarks.isEmpty)
        // The saved list still has it.
        await actions.loadBookmarks(of: [door.deviceID])
        #expect(actions.bookmarks.isEmpty)

        answer.release()
        if !succeeds {
            await waitUntil { !actions.bookmarks.isEmpty }
            #expect(actions.message == "Couldn't remove the bookmark.")
        }
        await actions.loadBookmarks(of: [door.deviceID])
        #expect(actions.bookmarks == (succeeds ? [] : [bookmark]))
    }
}

@MainActor
@Suite("Saving the open clip")
struct ClipExportTests {
    @Test("says that the clip is being prepared, wherever it goes", arguments: RecordingExportDestination.allCases)
    func preparing(destination: RecordingExportDestination) {
        let clip = PlayableRecording(
            id: "clip", displayName: "clip", cameraID: UUID(), cameraName: "Front Door", channel: 0, startDate: nil, endDate: nil,
            highQuality: .init(url: URL(filePath: "/clip"), file: nil), lowQuality: nil, initialQuality: .high
        )
        let export = ClipExport()
        export.start(destination, of: RecordingPlaybackEngine(recording: clip)) { throw CancellationError() }
        #expect(export.state == .preparing("Preparing clip…"))
        export.cancel()
    }
}
