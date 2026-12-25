import Foundation
import AVFoundation
import Observation
import OSLog
import ReolinkAPI

private let log = Logger(subsystem: "com.reolens.app", category: "playback.engine")

/// Orchestrates streaming, playback, and explicit export for a single
/// `PlayableRecording`. `ClipPlayback` makes one for each clip that
/// opens, and `ClipView` shows its observable state.
///
/// The engine sits above `ChunkedResourceLoader` (streaming bytes
/// straight into AVPlayer) and `RecordingDownloader` (the full-file
/// path used by Export). Both are cache-aware: a previously-streamed
/// or previously-downloaded clip is served from disk on the second
/// tap.
@MainActor
@Observable
public final class RecordingPlaybackEngine {

    // MARK: - Observable state

    public enum Status: Equatable, Sendable {
        case idle
        /// First-frame bytes are being fetched. AVPlayer is wired up
        /// but `isReadyToPlay` is still false.
        case loading
        /// AVPlayer reports `.readyToPlay`. UI swaps the spinner for
        /// the video surface.
        case ready
        case failed(String)
    }

    public private(set) var status: Status = .idle
    /// Current quality variant being played. Mutating it triggers a
    /// soft swap (capture currentTime, swap player item, seek, resume).
    public private(set) var currentQuality: RecordingQuality = .low
    /// Underlying AVPlayer instance. Exposed read-only so the
    /// platform-specific view representable can attach it to an
    /// `AVPlayerLayer` / `AVPlayerView` / `AVPlayerViewController`.
    /// Replaced when the user switches quality.
    public private(set) var player: AVPlayer?
    /// Duration of the active asset, in seconds. Driven by an
    /// `AVPlayerItem` observation; 0 until the asset reports.
    public private(set) var duration: TimeInterval = 0
    /// Bytes received by the streaming loader. Useful for the
    /// "loading" panel before the first frame and for the export
    /// progress bar afterwards.
    public private(set) var bytesReceived: Int64 = 0
    /// Total bytes for the current variant. Populated once the
    /// streaming probe resolves or from the variant's hint.
    public private(set) var totalBytes: Int64 = 0
    /// True when the streaming loader has the full file on disk.
    /// Unlocks Export-from-cache paths.
    public private(set) var isFullyCached: Bool = false

    /// False once it has been paused for a moment, or has ended. True while it waits for more video.
    private(set) var isPlaying = false

    /// Whether video comes from the camera now, or would if more were needed.
    var loadsFromCamera: Bool {
        Self.loadsFromCamera(
            status: status, isPlaying: isPlaying,
            isOnDevice: isFullyCached || recording.variant(for: currentQuality)?.url.isFileURL == true
        )
    }

    nonisolated static func loadsFromCamera(status: Status, isPlaying: Bool, isOnDevice: Bool) -> Bool {
        if isOnDevice { return false }
        switch status {
        case .loading: return true
        case .ready: return isPlaying
        case .idle, .failed: return false
        }
    }

    // MARK: - Inputs

    public private(set) var recording: PlayableRecording
    private let startsAt: TimeInterval
    private let playsAtOnce: Bool
    private let keepsClip: Bool

    // MARK: - Private

    /// Active resource loader for the streaming path. Nil when the
    /// active variant is a `file://` URL (already-cached bookmark).
    private var loader: ChunkedResourceLoader?
    /// AVPlayerItem KVO for status + duration.
    private var statusObservation: NSKeyValueObservation?
    private var durationObservation: NSKeyValueObservation?
    private var playingObservation: NSKeyValueObservation?
    /// Runs while the player is paused, until that counts.
    private var pauseTask: Task<Void, Never>?
    private let pauseHasLasted: @MainActor () async -> Void
    private var hasShownPicture = false
    /// Poll task that mirrors the loader's actor state into our
    /// observable properties. Cheap (timer-driven) and only runs
    /// while a streaming variant is active.
    private var loaderPollTask: Task<Void, Never>?

    /// `startsAt` is in seconds from the start of the recording. With `playsAtOnce: false` the
    /// player waits, paused, on its first picture. With `keepsClip: false` `stop()`
    /// deletes what was loaded, and nothing is added to the clip cache. `pauseHasLasted`
    /// returns when a pause is long enough for something else to use the camera.
    public init(
        recording: PlayableRecording, startsAt: TimeInterval = 0, playsAtOnce: Bool = true, keepsClip: Bool = true,
        pauseHasLasted: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(1)) }
    ) {
        self.recording = recording
        self.startsAt = startsAt
        self.playsAtOnce = playsAtOnce
        self.keepsClip = keepsClip
        self.pauseHasLasted = pauseHasLasted
    }

    // MARK: - Lifecycle

    /// Start playback at the recording's `initialQuality`. Safe to
    /// call multiple times; subsequent calls re-load the active
    /// variant (useful for an explicit "Retry" button).
    public func start() {
        currentQuality = recording.initialQuality
        load(quality: currentQuality, resumingFrom: max(0, startsAt + recording.start(in: currentQuality)))
    }

    /// Tear down playback and cancel any in-flight downloads.
    public func stop() {
        teardown()
        status = .idle
        player = nil
    }

    /// Swap to the other quality if available. Captures the current
    /// playback time so the user resumes at the same instant — the
    /// "I want to see this in HD" gesture should never lose context.
    public func switchQuality(to quality: RecordingQuality) {
        guard quality != currentQuality,
              recording.variant(for: quality) != nil else { return }
        let shift = recording.start(in: quality) - recording.start(in: currentQuality)
        let resumeTime = player.map { max(0, $0.currentTime().seconds + shift) }
        load(quality: quality, resumingFrom: resumeTime?.isFinite == true ? resumeTime : nil)
    }

    /// Makes `quality` available, once its address on the camera is known.
    func add(_ quality: RecordingQuality, at url: URL) { recording.add(quality, at: url) }

    /// The Low clip was found while High plays, and goes on playing.
    func add(low file: SearchFile) { recording.add(low: file) }

    /// What is known by now about the same clip.
    func add(from newer: PlayableRecording) { recording.add(from: newer) }

    // MARK: - Internal: variant load

    private func load(quality: RecordingQuality, resumingFrom: TimeInterval?) {
        teardown()
        currentQuality = quality
        guard let variant = recording.variant(for: quality) else {
            status = .failed("No \(quality.label.lowercased())-quality variant available.")
            return
        }
        status = .loading
        hasShownPicture = false
        bytesReceived = 0
        totalBytes = variant.expectedSize ?? 0
        isFullyCached = false

        // file:// path: bookmark replay or a previously-cached clip
        // (we point at it directly). No resource loader needed.
        if variant.url.isFileURL {
            let asset = AVURLAsset(url: variant.url)
            let item = AVPlayerItem(asset: asset)
            let player = AVPlayer(playerItem: item)
            self.player = player
            observe(item: item, player: player, resumingFrom: resumingFrom)
            // Size hint for the export-progress UI even though we
            // don't need to download anything.
            if let size = (try? FileManager.default.attributesOfItem(atPath: variant.url.path)[.size] as? Int64), size > 0 {
                totalBytes = size
                bytesReceived = size
                isFullyCached = true
            }
            if playsAtOnce { player.play() }
            return
        }

        // Streaming path: pre-cached file in our recording cache?
        // Same behavior as file:// — skip the resource loader.
        if let cached = RecordingDownloader.cachedFile(for: variant.url, camera: recording.cameraID) {
            let asset = AVURLAsset(url: cached)
            let item = AVPlayerItem(asset: asset)
            let player = AVPlayer(playerItem: item)
            self.player = player
            observe(item: item, player: player, resumingFrom: resumingFrom)
            if let size = (try? FileManager.default.attributesOfItem(atPath: cached.path)[.size] as? Int64), size > 0 {
                totalBytes = size
                bytesReceived = size
                isFullyCached = true
            }
            if playsAtOnce { player.play() }
            return
        }

        // Streaming path: install the resource loader against a
        // `reolens-stream://` placeholder URL.
        let loader = ChunkedResourceLoader(upstreamURL: variant.url, camera: recording.cameraID, keepsClip: keepsClip)
        self.loader = loader
        let asset = AVURLAsset(url: loader.placeholderURL)
        asset.resourceLoader.setDelegate(loader, queue: .main)
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        self.player = player
        observe(item: item, player: player, resumingFrom: resumingFrom)
        beginLoaderPolling()
        if playsAtOnce { player.play() }
    }

    /// Wire AVPlayer item observations so the engine's UI state
    /// stays in sync with the actual playback layer. Removed in
    /// `teardown` to avoid leaks.
    private func observe(item: AVPlayerItem, player: AVPlayer, resumingFrom: TimeInterval?) {
        // Tells the jump which picture is there. Added later, it would hold up a stored file.
        let output = AVPlayerItemVideoOutput(outputSettings: nil)
        if let resumingFrom, resumingFrom > 0.5 { item.add(output) }
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard let self else { return }
            Task { @MainActor in
                switch item.status {
                case .readyToPlay:
                    if let t = resumingFrom, t > 0.5 {
                        await self.jump(to: CMTime(seconds: t, preferredTimescale: 600), in: item, of: player, output: output)
                    }
                    // During the jump, another variant may have started to load.
                    if self.player === player, case .loading = self.status { self.status = .ready }
                case .failed:
                    if let error = item.error { log.error("A clip can't be played: \(ConnectErrorDetail.codes(for: error), privacy: .public)") }
                    self.status = .failed(Self.message(for: item.error))
                case .unknown:
                    break
                @unknown default:
                    break
                }
            }
        }
        isPlaying = playsAtOnce
        playingObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player === player else { return }
                self.playingChanged(isPaused: player.timeControlStatus == .paused)
            }
        }
        durationObservation = item.observe(\.duration, options: [.new, .initial]) { [weak self] item, _ in
            let secs = CMTimeGetSeconds(item.duration)
            guard secs.isFinite, secs > 0 else { return }
            Task { @MainActor [weak self] in
                self?.duration = secs
            }
        }
    }

    /// AVPlayer reports a pause also in passing: `pause()` and `play()` take effect later, so
    /// the report of the one before can come after the next, and its controls pause while the
    /// person moves through the clip. Pictures would start to load beside the clip each time.
    private func playingChanged(isPaused: Bool) {
        guard isPaused else {
            pauseTask?.cancel()
            pauseTask = nil
            isPlaying = true
            return
        }
        guard isPlaying, pauseTask == nil else { return }
        pauseTask = Task { [weak self, pauseHasLasted] in
            await pauseHasLasted()
            guard !Task.isCancelled, let self else { return }
            pauseTask = nil
            isPlaying = false
        }
    }

    /// Returns once the picture there can be seen. On a slow camera, AVPlayer ends a jump
    /// after about 9 seconds as if it had worked. It then keeps the old picture, even
    /// when the new one is loaded, until it jumps somewhere else.
    private func jump(to time: CMTime, in item: AVPlayerItem, of player: AVPlayer, output: AVPlayerItemVideoOutput) async {
        defer { item.remove(output) }
        // Up to one key frame early, never late. `false` means that a newer jump took over.
        guard await player.seek(to: time, toleranceBefore: .positiveInfinity, toleranceAfter: .zero),
              item.tracks.contains(where: { $0.assetTrack?.mediaType == .video }) else { return }
        var checks = 0, nudges = 0
        while self.player === player, status == .loading {
            let now = item.currentTime()
            var shown = CMTime.invalid
            if output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: &shown) != nil, abs((now - shown).seconds) < 1 { return }
            // The range can start or end a little beside the current time.
            let isLoaded = item.loadedTimeRanges.contains { abs((CMTimeClampToRange(now, range: $0.timeRangeValue) - now).seconds) < 0.5 }
            checks = isLoaded ? checks + 1 : 0
            if checks == 40 {
                // A loaded part without any picture shouldn't keep the rest from playing.
                if nudges == 10 { return }
                checks = 0
                nudges += 1
                guard await player.seek(to: now + CMTime(seconds: 0.1, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero),
                      self.player === player, status == .loading,
                      await player.seek(to: now, toleranceBefore: .positiveInfinity, toleranceAfter: .zero) else { return }
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// The system's own text can name the clip's file, so only a failed request gets a text of its own.
    nonisolated static func message(for error: (any Error)?) -> String {
        guard let error, ConnectFailureMessage.isRequest(error) else {
            return "The clip may be damaged, or the camera may still be saving it. Try again in a moment."
        }
        return ConnectFailureMessage.text(for: error)
    }

    private func beginLoaderPolling() {
        loaderPollTask?.cancel()
        loaderPollTask = Task { [weak self] in
            var stuck = 0
            var receivedBefore: Int64 = 0
            while !Task.isCancelled {
                guard let self else { return }
                guard let loader = await self.loader else { return }
                let received = await loader.engine.bytesReceived
                let total = await loader.engine.totalBytes ?? 0
                let complete = await loader.engine.isComplete
                await MainActor.run {
                    if received > self.bytesReceived { self.bytesReceived = received }
                    if total > self.totalBytes { self.totalBytes = total }
                    if complete && !self.isFullyCached { self.isFullyCached = true }
                }
                if complete { return }
                // Once a clip plays, AVPlayer doesn't report a piece that failed to load.
                // It waits, and may ask again. After 2 seconds of that, it's an error.
                let hasFailed = await loader.engine.hasFailed
                if !self.waitsForVideo || received > receivedBefore { stuck = 0 } else if hasFailed { stuck += 1 }
                receivedBefore = received
                if stuck == 8, self.player?.currentItem?.status != .failed, !Task.isCancelled {
                    self.teardown()
                    self.status = .failed("This recording stopped loading. Close it and open it again.")
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// Whether the player should be playing, or waits on its first picture, but has
    /// nothing to show.
    private var waitsForVideo: Bool {
        if status == .loading { return true }
        guard let player, let item = player.currentItem else { return false }
        let hasPicture = item.loadedTimeRanges.contains { $0.timeRangeValue.containsTime(item.currentTime()) }
        if hasPicture { hasShownPicture = true }
        switch player.timeControlStatus {
        // The jump to the start can end without its picture. Later, a pause is just a pause.
        case .paused: return !hasShownPicture
        case .waitingToPlayAtSpecifiedRate: return true
        // Without sound, its clock can run on through a part that isn't loaded.
        case .playing: return !hasPicture
        @unknown default: return false
        }
    }

    private func teardown() {
        loaderPollTask?.cancel()
        loaderPollTask = nil
        statusObservation?.invalidate()
        statusObservation = nil
        durationObservation?.invalidate()
        durationObservation = nil
        playingObservation?.invalidate()
        playingObservation = nil
        pauseTask?.cancel()
        pauseTask = nil
        isPlaying = false
        player?.pause()
        loader?.cancel()
        loader = nil
    }

    // MARK: - Export support

    /// Ensure the recording is fully downloaded at `quality`, then
    /// return the local file URL. Reuses a previously-completed
    /// stream (or a previously-completed `RecordingDownloader`
    /// fetch) when available. Errors propagate through Swift's
    /// throw mechanism so the export router can surface a single
    /// failure path.
    public func prepareFullDownload(quality: RecordingQuality) async throws -> URL {
        guard let variant = recording.variant(for: quality) else {
            throw EngineError.qualityUnavailable(quality)
        }
        if variant.url.isFileURL,
           FileManager.default.fileExists(atPath: variant.url.path) {
            return variant.url
        }
        if let cached = RecordingDownloader.cachedFile(for: variant.url, camera: recording.cameraID) {
            return cached
        }
        // If the active variant is already streaming and complete,
        // honor that. (The engine's polling has already promoted to
        // cache in this case.)
        if quality == currentQuality, let loader,
           await loader.engine.isComplete,
           let completed = await loader.engine.completedFileURL {
            return completed
        }
        // Cold path: a one-shot download. Its parallel Range engine
        // is faster than the resource-loader path for full files
        // because the resource loader is keyed off AVPlayer's read
        // pattern, not raw throughput.
        return try await PlayableRecordingTransferable.fullDownload(from: variant.url, camera: recording.cameraID)
    }

    public enum EngineError: Error, LocalizedError, Sendable, Equatable {
        case qualityUnavailable(RecordingQuality)

        public var errorDescription: String? {
            switch self {
            case .qualityUnavailable(let q):
                "The \(q.label.lowercased())-quality version of this recording isn't available."
            }
        }
    }
}
