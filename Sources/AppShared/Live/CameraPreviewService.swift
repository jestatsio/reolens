import Combine
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import ReolinkAPI
import os
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Owns the on-disk preview-snapshot cache for each (cameraID, channel)
/// pair. Added in 0.4.0 alongside the static-preview-by-default grid
/// mode (Settings > Viewing > Live Previews).
///
/// Cache layout (under `~/Library/Caches/Reolens/previews/`):
///
///     {cameraId-uuid}-ch{n}.jpg
///
/// Caches are intentionally NOT synced via iCloud — they're regenerable
/// artifacts, not metadata (AGENTS.md §7 schema is untouched). The
/// system may purge them under storage pressure; that's fine — the
/// grid will refetch on next render.
///
/// All writes go through this actor so concurrent refresh calls don't
/// race on the same file. Reads use `try Data(contentsOf:)` directly
/// because they need to be synchronous in SwiftUI view bodies; reading
/// a file mid-write yields either old or new bytes, never garbage,
/// because we write to a temp file and atomically replace.
public actor CameraPreviewService {
    public static let shared = CameraPreviewService()

    private let log = Logger(subsystem: "com.reolens.Reolens", category: "PreviewCache")
    private let session: URLSession
    private let directory: URL
    /// How far each saved picture is turned, by file name. Not in the caches: the widgets'
    /// pictures stay when the system empties those.
    private let turnsFile: URL

    /// Refresh tasks in flight, keyed by cache filename, so two callers
    /// asking for the same preview only trigger one HTTP fetch.
    private var inflight: [String: Task<Data?, Never>] = [:]

    public init(urlSession: URLSession? = nil, directory: URL? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 8
        self.session = urlSession ?? URLSession(configuration: config)
        self.directory = directory ?? Self.cachesPreviewDirectory
        turnsFile = (directory ?? URL.applicationSupportDirectory.appending(path: "Reolens", directoryHint: .isDirectory))
            .appending(path: "PreviewTurns.json")
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    /// Synchronous read of the cached preview, if present. Safe to call
    /// from a SwiftUI view body via a small wrapper that schedules an
    /// `await` for the live data.
    nonisolated public func cachedData(cameraID: UUID, channel: Int) -> Data? {
        let url = Self.fileURL(in: directory, cameraID: cameraID, channel: channel)
        return try? Data(contentsOf: url)
    }

    /// File modification time, used to show "↻ updated <ago>" overlays
    /// on tiles. Nil if there's no cached preview yet.
    nonisolated public func cachedAt(cameraID: UUID, channel: Int) -> Date? {
        let url = Self.fileURL(in: directory, cameraID: cameraID, channel: channel)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let mod = attrs[FileAttributeKey.modificationDate] as? Date else { return nil }
        return mod
    }

    /// Download a fresh JPEG from the camera's `cmd=Snap` endpoint and
    /// store it in the cache, turned as the user turned the video. Returns it
    /// as the camera sees it, or nil on any failure (network error, non-200
    /// response, write error). Multiple concurrent calls for the same
    /// (cameraID, channel) deduplicate to a single HTTP request.
    /// - Parameter turn: The user's rotation of this camera, in degrees clockwise.
    @discardableResult
    public func refresh(snapshotURL: URL, cameraID: UUID, channel: Int, turn: Int) async -> Data? {
        let key = Self.fileName(cameraID: cameraID, channel: channel)
        if let existing = inflight[key] {
            return await existing.value
        }
        let task = Task<Data?, Never> { [self, log] in
            do {
                let (data, response) = try await session.data(from: snapshotURL)
                if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                    // AGENTS.md §11 — don't log the URL, which holds the token.
                    // Status only.
                    log.warning("Snap returned HTTP \(http.statusCode, privacy: .public); preview not updated")
                    return nil
                }
                // A refused token comes back as HTTP 200 with an error text.
                guard data.isJPEG else {
                    log.info("Snap returned no picture; preview not updated")
                    return nil
                }
                try save(data, turnedBy: 0, asked: turn, cameraID: cameraID, channel: channel)
                return data
            } catch {
                log.warning("Preview refresh failed: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
                return nil
            }
        }
        inflight[key] = task
        defer { inflight[key] = nil }
        return await task.value
    }

    // MARK: - Rotation

    /// The rotation of each camera since the app started, by file name. The user can
    /// turn a camera while its new picture is on the way.
    private var wanted: [String: Int] = [:]

    /// How far the saved picture is turned, in degrees clockwise. Nil when an older
    /// version saved it, which didn't note that.
    nonisolated func savedTurn(cameraID: UUID, channel: Int) -> Int? {
        readTurns()[Self.fileName(cameraID: cameraID, channel: channel)]
    }

    /// Turns the saved pictures of a camera as the user turned its video, for the app and
    /// the widgets. That can have happened on another device while this app was closed, so
    /// what counts is how each picture was saved. They keep their age, so they are replaced
    /// as soon as before.
    /// - Parameters:
    ///   - turns: The rotations by channel. A channel that isn't in it is at 0.
    ///   - old: Those before the change, or nil when they aren't known.
    func follow(cameraID: UUID, turns: [Int: Int], from old: [Int: Int]?) async {
        let prefix = cameraID.uuidString + "-ch"
        let known = readTurns().keys.filter { $0.hasPrefix(prefix) }
            .compactMap { Int($0.dropFirst(prefix.count).dropLast(".jpg".count)) }
        let channels = Set(turns.keys).union(known).union((old ?? [:]).keys)
        // All of them first: a new picture can be saved while an earlier one is turned.
        for channel in channels { wanted[Self.fileName(cameraID: cameraID, channel: channel)] = turns[channel] ?? 0 }
        for channel in channels.sorted() {
            let noted = savedTurn(cameraID: cameraID, channel: channel)
            guard let before = noted ?? old.map({ $0[channel] ?? 0 }) else { continue }
            await turn(cameraID: cameraID, channel: channel, from: before, to: turns[channel] ?? 0, isSure: noted != nil)
        }
    }

    /// - Parameter isSure: Whether `before` was noted. A guess stays without a note, so that
    ///   no privacy zone is drawn on a picture that may lie another way.
    private func turn(cameraID: UUID, channel: Int, from before: Int, to after: Int, isSure: Bool) async {
        let degrees = CameraEntry.normalized(after - before)
        guard degrees != 0 else { return }
        let published = SharedContainer.readLatestSnapshots().first { $0.cameraID == cameraID && $0.channel == channel }
        let date = cachedAt(cameraID: cameraID, channel: channel)
        var data: Data?
        if let own = cachedData(cameraID: cameraID, channel: channel) {
            data = Self.turned(own, by: degrees)
            do {
                if let data {
                    try write(data: data, cameraID: cameraID, channel: channel, date: date)
                } else {
                    // Better none than one that lies on its side.
                    try FileManager.default.removeItem(at: Self.fileURL(in: directory, cameraID: cameraID, channel: channel))
                }
            } catch {
                log.warning("Turned preview write failed: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
                return
            }
        }
        if data == nil {
            // The system can empty the caches. The widgets' picture stays then.
            data = published.flatMap(SharedContainer.jpeg(of:)).flatMap { Self.turned($0, by: degrees) }
        }
        if isSure { note(turn: after, cameraID: cameraID, channel: channel) }
        guard let published, let data else { return }
        await Self.publishToSharedContainer(
            data: data, cameraID: cameraID, channel: channel, cameraName: published.cameraName,
            date: date ?? published.lastUpdated)
    }

    /// Saves a picture turned as the user turned the video.
    /// - Parameters:
    ///   - lies: How far `data` is turned already.
    ///   - asked: The user's rotation when the picture was asked for. A later one wins.
    private func save(_ data: Data, turnedBy lies: Int, asked: Int, cameraID: UUID, channel: Int) throws {
        let turn = wanted[Self.fileName(cameraID: cameraID, channel: channel)] ?? asked
        guard let data = Self.turned(data, by: turn - lies) else { throw CocoaError(.fileReadCorruptFile) }
        try write(data: data, cameraID: cameraID, channel: channel)
        note(turn: turn, cameraID: cameraID, channel: channel)
    }

    private func note(turn: Int, cameraID: UUID, channel: Int) {
        let key = Self.fileName(cameraID: cameraID, channel: channel)
        changeTurns { $0[key] = turn }
    }

    private func changeTurns(_ change: (inout [String: Int]) -> Void) {
        let old = readTurns()
        var turns = old
        change(&turns)
        guard turns != old else { return }
        do {
            try FileManager.default.createDirectory(at: turnsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(turns).write(to: turnsFile, options: .atomic)
        } catch {
            log.warning("Couldn't note how a preview is turned: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
        }
    }

    nonisolated private func readTurns() -> [String: Int] {
        // safe: without the notes, pictures count as saved by an older version.
        (try? JSONDecoder().decode([String: Int].self, from: Data(contentsOf: turnsFile))) ?? [:]
    }

    /// Clockwise, in steps of 90. Nil when it can't be read.
    static func turned(_ jpeg: Data, by degrees: Int) -> Data? {
        let turn = CameraEntry.normalized(degrees)
        guard turn != 0 else { return jpeg }
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let isSideways = turn % 180 != 0
        let width = isSideways ? image.height : image.width, height = isSideways ? image.width : image.height
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        // Core Graphics turns the other way.
        context.rotate(by: -CGFloat(turn) * .pi / 180)
        context.draw(image, in: CGRect(
            x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2,
            width: CGFloat(image.width), height: CGFloat(image.height)))
        return context.makeImage().flatMap { jpegData(from: $0, quality: 0.85) }
    }

    /// Overwrite the preview cache with bytes captured from a live
    /// decoded frame (e.g. when the user opens a single-channel detail
    /// view, the first keyframe doubles as the freshest possible
    /// preview). Skips the network entirely.
    /// - Parameter turn: The user's rotation that the picture has already.
    public func storeFromLive(data: Data, cameraID: UUID, channel: Int, turn: Int) async {
        do {
            try save(data, turnedBy: turn, asked: turn, cameraID: cameraID, channel: channel)
        } catch {
            log.warning("Live-frame preview write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Encode a `CGImage` to JPEG and store it as the preview for this
    /// (cameraID, channel). Called from the live-tile views the moment
    /// the player emits its first decoded frame so the next grid render
    /// in preview mode reflects what the camera is showing *right now*.
    public func storeFromLive(cgImage: CGImage, cameraID: UUID, channel: Int, turn: Int) async {
        guard let data = Self.jpegData(from: cgImage, quality: 0.85) else { return }
        await storeFromLive(data: data, cameraID: cameraID, channel: channel, turn: turn)
    }

    /// 0.5.0 — store the live frame to both the local app cache AND the
    /// shared App-Group container so the WidgetKit extension can render
    /// it. `cameraName` and `channelName` round out the metadata the
    /// `CameraSnapshotWidget` shows alongside the image. Last-motion
    /// timestamp comes from `EventNotifier.recordWidgetEvent(...)`
    /// independently.
    ///
    /// Best-effort: a missing App Group entitlement (ad-hoc dev build,
    /// see AGENTS.md §1 carve-outs) drops the widget-side write
    /// silently while still updating the local cache. AGENTS.md §16.
    public func storeFromLiveAndPublishToWidget(
        cgImage: CGImage,
        cameraID: UUID,
        channel: Int,
        turn: Int,
        cameraName: String
    ) async {
        await storeFromLive(cgImage: cgImage, cameraID: cameraID, channel: channel, turn: turn)
        await publishSaved(cameraID: cameraID, channel: channel, cameraName: cameraName)
    }

    /// Gives the widgets the saved picture.
    func publishSaved(cameraID: UUID, channel: Int, cameraName: String) async {
        guard let data = cachedData(cameraID: cameraID, channel: channel) else { return }
        await Self.publishToSharedContainer(data: data, cameraID: cameraID, channel: channel, cameraName: cameraName)
    }

    /// Publish a snapshot + cameraName tuple into the App-Group shared
    /// container. Merges with the existing `LatestSnapshots.plist`:
    /// previous entries for OTHER cameras are preserved; the entry for
    /// `(cameraID, channel)` is replaced. Triggers a `WidgetCenter`
    /// reload so the widget refreshes within a few seconds.
    nonisolated public static func publishToSharedContainer(
        data: Data,
        cameraID: UUID,
        channel: Int,
        cameraName: String,
        date: Date = .now
    ) async {
        do {
            let isKnown = SharedContainer.readLatestSnapshots().contains {
                $0.cameraID == cameraID && $0.channel == channel && $0.cameraName == cameraName
            }
            guard try SharedContainer.saveSnapshot(
                data, cameraID: cameraID, channel: channel, cameraName: cameraName, date: date) else { return }
            await reloadWidgetTimelines()
            #if os(iOS)
            await WatchLink.shared.sendSoon()
            #endif
            // A control shows the name, not the picture.
            if !isKnown { reloadControls() }
        } catch {
            Self.publishLogger.debug("Skipping widget publish (likely no App Group entitlement): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// `SharedContainer.forgetCameras`, and lets the widgets and controls know.
    nonisolated static func forgetCameras(except listed: Set<UUID>? = nil) async {
        guard SharedContainer.forgetCameras(except: listed) else { return }
        await reloadWidgetTimelines()
        reloadControls()
    }

    nonisolated private static func reloadControls() {
        #if canImport(WidgetKit)
        ControlCenter.shared.reloadAllControls()
        #endif
    }

    /// Static logger so the `nonisolated public static func
    /// publishToSharedContainer` doesn't reach for the actor's
    /// instance logger.
    private static let publishLogger = Logger(subsystem: "com.reolens.Reolens", category: "PreviewWidgetPublish")

    /// Reload widget timelines after a fresh write. WidgetKit lives in
    /// the iOS / macOS frameworks (not SPM-buildable on Linux), but we
    /// only ship for Apple platforms anyway — `canImport(WidgetKit)`
    /// covers macOS, iOS, iPadOS without churn.
    private nonisolated static func reloadWidgetTimelines() async {
        #if canImport(WidgetKit)
        await MainActor.run {
            WidgetCenter.shared.reloadAllTimelines()
        }
        #endif
    }

    /// JPEG-encode a `CGImage` with ImageIO. Quality is 0.85 — visibly
    /// indistinguishable from the source on a grid tile and ~3× smaller
    /// on disk than the source PNG would be.
    private static func jpegData(from cgImage: CGImage, quality: Double) -> Data? {
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutable as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutable as Data
    }

    /// Atomic write to the cache directory: write to a tempfile in the
    /// same directory, then `replaceItemAt` to move it onto the target.
    /// Keeps concurrent readers from seeing a half-written file.
    /// - Parameter date: When the picture was taken. Now, unless given.
    private func write(data: Data, cameraID: UUID, channel: Int, date: Date? = nil) throws {
        let target = Self.fileURL(in: directory, cameraID: cameraID, channel: channel)
        let temp = directory.appendingPathComponent("." + Self.fileName(cameraID: cameraID, channel: channel) + ".tmp-\(UUID().uuidString)")
        try data.write(to: temp, options: .atomic)
        if FileManager.default.fileExists(atPath: target.path) {
            _ = try FileManager.default.replaceItemAt(target, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: target)
        }
        if let date { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: target.path) }
        NotificationCenter.default.post(name: Self.didSave, object: nil, userInfo: ["file": target.lastPathComponent])
    }

    private static let didSave = Notification.Name("com.reolens.cameraPreviewSaved")

    /// Tells on the main thread that a new picture of this camera is saved. Saving
    /// announces it from a background thread, where a closure of a view would stop
    /// the app. So the filter is here and not in the view.
    nonisolated static func saves(cameraID: UUID, channel: Int) -> some Publisher<Void, Never> {
        let file = fileName(cameraID: cameraID, channel: channel)
        return NotificationCenter.default.publisher(for: didSave)
            .filter { $0.userInfo?["file"] as? String == file }
            .map { _ in () }
            .receive(on: DispatchQueue.main)
    }

    /// Delete the preview when a camera is removed. Called from
    /// `CameraStore.remove(...)` for tidiness; the OS would purge them
    /// anyway under storage pressure, but explicit cleanup keeps
    /// switched-account scenarios predictable.
    public func purge(cameraID: UUID) async {
        changeTurns { turns in turns = turns.filter { !$0.key.hasPrefix(cameraID.uuidString) } }
        guard let entries = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        let prefix = cameraID.uuidString + "-ch"
        for entry in entries where entry.lastPathComponent.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: entry)
        }
    }

    /// Deletes the previews of every camera that isn't in `cameras`. Only files
    /// named after a camera ID are touched.
    func purge(keeping cameras: Set<UUID>) {
        changeTurns { turns in turns = turns.filter { note in cameras.contains { note.key.hasPrefix($0.uuidString) } } }
        // safe: a folder that isn't there or can't be read has nothing to remove.
        guard let entries = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for entry in entries {
            // A half-written one starts with a dot.
            let name = entry.lastPathComponent.drop(while: { $0 == "." })
            guard name.dropFirst(36).hasPrefix("-ch"), let camera = UUID(uuidString: String(name.prefix(36))),
                  !cameras.contains(camera) else { continue }
            // safe: what stays is tried again at the next launch.
            try? FileManager.default.removeItem(at: entry)
        }
    }

    private static func fileName(cameraID: UUID, channel: Int) -> String {
        "\(cameraID.uuidString)-ch\(channel).jpg"
    }

    private static func fileURL(in directory: URL, cameraID: UUID, channel: Int) -> URL {
        directory.appendingPathComponent(fileName(cameraID: cameraID, channel: channel))
    }

    private static var cachesPreviewDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches
            .appendingPathComponent("Reolens", isDirectory: true)
            .appendingPathComponent("previews", isDirectory: true)
    }
}

/// UserDefaults key controlling whether the camera grid uses live RTSP
/// previews (current 0.3.0 behavior, opt-in in 0.4.0) or static cached
/// snapshots (new 0.4.0 default). Read by the grids that show
/// `LiveTile` at render time so flipping the Settings toggle takes
/// effect on the next layout pass.
public enum GridPreviewSetting {
    public static let liveGridDefaultsKey = "com.reolens.liveGridPreviews"

    public static var liveGridEnabled: Bool {
        UserDefaults.standard.bool(forKey: liveGridDefaultsKey)
    }
}
