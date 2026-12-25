import Foundation
import AVFoundation
import CoreImage
import Observation
import OSLog
import ReolinkAPI
@preconcurrency import CoreMedia
@preconcurrency import CoreVideo
@preconcurrency import VideoToolbox
#if os(macOS)
import AppKit
#elseif os(iOS) || os(tvOS) || os(visionOS)
import UIKit
#endif

private let log = Logger(subsystem: "com.reolens.streaming", category: "player")

/// 0.6.1 — TTFF (time-to-first-frame) signposter. Begins on `start()`
/// and ends on the first `enqueue(_:)`. Use `xcrun xctrace record
/// --template Time\ Profiler` or open Instruments with the os_signpost
/// instrument to capture the interval.
///
/// Subsystem / category match the `os.Logger` above so Console.app and
/// Instruments group the signposts under the same source.
private let ttffSignposter = OSSignposter(
    subsystem: "com.reolens.streaming",
    category: "TTFF"
)

public enum LivePlayerState: Sendable, Equatable {
    case idle
    /// Until the first picture is on the screen.
    case connecting
    case playing
    /// Someone called `stop()`. A stream that ends on its own is `failed`.
    case stopped
    case failed(String)

    /// The camera refused the password, or closed the connection when it got
    /// it. Trying again can lock the account, so only a person may do that.
    public var isPasswordRefused: Bool {
        [RTSPError.authenticationFailed, .closedAtLogin].contains { self == .failed($0.description) }
    }

    /// The camera fell silent when it got the login. That says nothing about
    /// the password, but here too, trying again and again can lock the account.
    public var isLoginUnanswered: Bool {
        self == .failed(RTSPError.unansweredLogin.description)
    }
}

/// Unchecked-Sendable wrapper for a `CVPixelBuffer` reference being
/// shipped between isolation domains (VT's private callback queue →
/// MainActor for storage in `latestPixelBuffer`). CVPixelBuffer isn't
/// Sendable under Swift 6 strict concurrency, but we only ever hand
/// the reference across — never mutate the buffer — so the unchecked
/// conformance is safe in this specific use.
private struct SendablePixelBuffer: @unchecked Sendable {
    let buffer: CVPixelBuffer
}

/// Orchestrates: RTSP client → H.264 or H.265 depacketizer → AVSampleBufferDisplayLayer.
///
/// Codec is detected from the SDP rtpmap field; the appropriate pipeline (H.264 vs
/// HEVC) is chosen automatically — the caller doesn't need to know in advance.
@MainActor
@Observable
public final class LiveVideoPlayer {

    public let displayLayer: AVSampleBufferDisplayLayer
    public private(set) var state: LivePlayerState = .idle
    /// Natural pixel size of the decoded video, observed from the first
    /// `CMSampleBuffer` of each stream. `nil` until decoding starts. Useful for
    /// detecting dual-lens cameras (stitched frames at ~32:9 = 3.55).
    public private(set) var naturalSize: CGSize?
    /// Degrees clockwise that put the video upright. It can change when the
    /// player falls back to another stream of the camera.
    public private(set) var uprightTurn = 0
    /// The stream that plays, which isn't always the first of `urls`.
    @ObservationIgnored
    private var playingStream = StreamKind.main

    /// Clockwise rotation in degrees applied by the host view.
    public var rotationDegrees: Int = 0

    /// Latest decoded video frame, kept for snapshot capture. Updated
    /// by a parallel `VTDecompressionSession` that consumes the same
    /// samples we hand to `AVSampleBufferDisplayLayer` — extracting
    /// the layer's already-decoded output isn't possible through any
    /// public API (CALayer.render(in:) returns black on media layers;
    /// UIView.drawHierarchy bypasses the hardware-compositing path
    /// AVSampleBufferDisplayLayer uses). The parallel decode doubles
    /// the per-tile CPU cost but only for tiles whose snapshot path
    /// is ever exercised; the cost is negligible for sub-stream
    /// 640×360 H.264 (grid tiles) and acceptable for main-stream
    /// 4K H.265 (single-channel views).
    ///
    /// `@ObservationIgnored` so SwiftUI doesn't re-render on every
    /// decoded frame.
    @ObservationIgnored
    public private(set) var latestPixelBuffer: CVPixelBuffer?

    /// Turn off before `start()` to save that second decode where nobody can
    /// take a snapshot.
    @ObservationIgnored
    public var keepsSnapshots = true
    /// So a test doesn't have to wait.
    @ObservationIgnored
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// Waits until another stream may open. A hub that restarts drops every
    /// tile at once, and turns away streams that come back together. The first
    /// connection doesn't use it: whoever calls `start()` has waited already.
    @ObservationIgnored
    public var waitForTurn: @Sendable () async -> Void = {}
    /// A connection that lasted this long was a good one, so the next break
    /// gets all of `returnPauses` again. Hubs that freeze a stream do it sooner.
    @ObservationIgnored
    var goodAfter: Duration = .seconds(120)
    /// After a picture, how long to wait before each new try at the same
    /// address. Long enough for a camera or hub to restart.
    nonisolated static let returnPauses: [Duration] = [.zero, .seconds(5), .seconds(10), .seconds(20), .seconds(40)]

    /// The VT session used to populate `latestPixelBuffer`. Created
    /// lazily on the first sample whose format description we see;
    /// recreated whenever the format changes (rare — only on stream
    /// restart), and at the next keyframe after the system took it
    /// away. Nil when no samples have flowed through yet, or after
    /// `removePicture()`.
    @ObservationIgnored
    private(set) var snapshotSession: VTDecompressionSession?
    @ObservationIgnored
    private var snapshotFormatDescription: CMFormatDescription?
    /// Goes up when the picture is removed.
    @ObservationIgnored
    private var pictureGeneration = 0
    @ObservationIgnored
    private lazy var snapshotCIContext = CIContext(options: nil)

    /// URLs to try in order, because models differ. Every `start()` begins with the first,
    /// the best picture: a camera answers 404 at once for one it doesn't know.
    private let urls: [URL]
    /// A file to play over and over instead of `urls`.
    private let loop: URL?
    private let username: String
    private let password: String
    private(set) var client: RTSPClient?
    /// Readable so a test can wait for a session to end.
    private(set) var task: Task<Void, Never>?

    public convenience init(url: URL, username: String, password: String) {
        self.init(urls: [url], username: username, password: password)
    }

    public convenience init(urls: [URL], username: String, password: String, rotationDegrees: Int = 0) {
        precondition(!urls.isEmpty, "at least one URL is required")
        self.init(urls: urls, loop: nil, username: username, password: password, rotationDegrees: rotationDegrees)
    }

    /// Plays a short video file over and over, as if it were a camera. Plays
    /// until `stop()`. Letting go of the player doesn't end it.
    public convenience init(looping file: URL, rotationDegrees: Int = 0) {
        self.init(urls: [], loop: file, username: "", password: "", rotationDegrees: rotationDegrees)
    }

    private init(urls: [URL], loop: URL?, username: String, password: String, rotationDegrees: Int) {
        self.urls = urls
        self.loop = loop
        self.username = username
        self.password = password
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspectFill
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        // Disable implicit animations on bounds/position so resize-during-layout
        // doesn't fade the layer in/out (it would still render, but let's be
        // explicit so we can rule it out as a source of black flicker).
        layer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "contents": NSNull(),
            "transform": NSNull()
        ]
        self.displayLayer = layer
        self.rotationDegrees = rotationDegrees
    }

    public func start() {
        guard task == nil else { return }
        state = .connecting
        let urls = self.urls
        let loop = self.loop
        let user = self.username
        let pass = self.password

        // 0.6.1 TTFF — begin an Instruments-visible interval. Ended in
        // `enqueue(_:)` when the first sample lands on the display
        // layer. Each `start()` gets a fresh signpost ID so concurrent
        // players are individually measurable.
        ttffSignpostID = ttffSignposter.makeSignpostID()
        ttffSignpostState = ttffSignposter.beginInterval(
            "TTFF",
            id: ttffSignpostID!
        )

        task = Task { [weak self] in
            if let loop {
                await self?.runLoop(loop)
            } else {
                await self?.runSession(urls: urls, username: user, password: pass)
            }
        }
    }

    public func stop() {
        let t = task
        task = nil
        let c = client
        client = nil
        // Cancel before closing the connection, so the session can tell this
        // from a stream the camera dropped.
        t?.cancel()
        Task.detached { await c?.teardown() }
        removePicture()
        state = .stopped
    }

    /// A picture is shown, or saved as a snapshot, only while it is live.
    private func removePicture() {
        pictureGeneration += 1
        displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        if let session = snapshotSession {
            VTDecompressionSessionInvalidate(session)
        }
        snapshotSession = nil
        snapshotFormatDescription = nil
        latestPixelBuffer = nil
    }

    /// Needs no watchdog: the frames are in memory, and a layer that fails is
    /// handled in `enqueue`.
    private func runLoop(_ url: URL) async {
        do {
            let file = try await LoopingFile.samples(of: url)
            try Task.checkCancellation()
            enqueuedSampleCount = 0
            droppedSampleCount = 0
            didSetTimebase = false
            state = .playing
            var start = ContinuousClock.now
            for index in 0... {
                let frame = try file.frame(index)
                let due = start + .seconds(frame.presentationTimeStamp.seconds)
                try await Task.sleep(until: due, clock: .continuous)
                // The wait can end just before `stop()` is called.
                try Task.checkCancellation()
                let late = ContinuousClock.now - due
                if late > .seconds(1) {
                    // The Mac or the app slept. Go on from here: the layer's
                    // clock stood still, and the missed frames would rush by.
                    start += late
                    didSetTimebase = false
                }
                enqueue(frame)
            }
        } catch {
            // `stop()` has set the state, and a new session may own it now.
            if Task.isCancelled { return }
            removePicture()
            // The error itself can hold the file's path.
            let nsError = error as NSError
            log.error("Looping a file failed: \(nsError.domain, privacy: .public) \(nsError.code)")
            state = .failed("The video file can't be played.")
        }
    }

    private func runSession(urls: [URL], username: String, password: String) async {
        var reason: RTSPError?
        var signedIn = false
        var hadPicture = false
        var index = 0
        var returns = 0
        while !Task.isCancelled {
            let url = urls[index]
            let began = ContinuousClock.now
            // Logged as public, so never the address.
            let pathLabel = url.path.isEmpty ? "(no path)" : url.lastPathComponent
            log.info("Attempting \(index + 1) of \(urls.count) path=\(pathLabel, privacy: .public)")
            do {
                try await playOne(url: url, username: username, password: password)
            } catch {
                let refusal = await client?.refusal
                if refusal != nil { signedIn = false } else if await client?.loginAccepted == true { signedIn = true }
                // `stop()` has set the state, and a new session may own it now.
                if Task.isCancelled { return }
                if state == .playing {
                    (hadPicture, reason) = (true, nil)
                    if ContinuousClock.now - began >= goodAfter { returns = 0 }
                }
                removePicture()
                log.warning("Live candidate \(index + 1) failed path=\(pathLabel, privacy: .public): \(ConnectErrorDetail.codes(for: error), privacy: .public)")
                var error = error as? RTSPError ?? .interrupted(error)
                // A keepalive found out before the stream ended.
                if refusal == .certain { error = .authenticationFailed }
                // The camera has taken the password, so this can have another
                // cause. But only once: the password may have changed.
                switch error {
                case .closedAtLogin where signedIn: (error, signedIn) = (.interrupted(error), false)
                case .unansweredLogin where signedIn: (error, signedIn) = (.connectionFailed(error), false)
                default: break
                }
                // This address worked a moment ago, so it may come back. The
                // others are for models that don't know it.
                let comesBack = hadPicture && returns < Self.returnPauses.count
                var isLast = !comesBack && index == urls.count - 1
                switch (error, reason) {
                case (.connectionFailed, _) where comesBack: reason = error
                // The other addresses have the same host, port and password.
                case (.connectionFailed, _), (.authenticationFailed, _), (.closedAtLogin, _), (.unansweredLogin, _),
                     (.unsupportedLogin, _):
                    reason = error
                    isLast = true
                // Models differ, so an unknown address says the least.
                case (_, nil), (_, .status(404)?): reason = error
                default: break
                }
                state = isLast ? .failed((reason ?? error).description) : .connecting
                // After the last address too, so a failed player doesn't hold
                // one of the hub's streams. Let go of the client first: during
                // the wait, `stop()` and `start()` can put a new one here.
                let c = client
                client = nil
                await c?.teardown()
                if isLast { return }
                if comesBack {
                    let pause = Self.returnPauses[returns] - (.now - began)
                    returns += 1
                    if pause > .zero { try? await sleep(pause) }
                    await waitForTurn()
                } else {
                    index += 1
                    (hadPicture, returns) = (false, 0)
                }
            }
        }
    }

    /// Run one URL's worth of session. Always throws, so the caller can try
    /// again: a live stream that ends was dropped by the camera or the hub.
    private func playOne(url: URL, username: String, password: String) async throws -> Never {
        enqueuedSampleCount = 0
        droppedSampleCount = 0
        didSetTimebase = false
        playingStream = StreamKind(address: url)
        let client = RTSPClient(configuration: .init(url: url, username: username, password: password))
        self.client = client

        let sdp = try await client.connect()
        guard let video = sdp.firstVideoTrack else { throw RTSPError.noVideoTrack }
        let codec = video.rtpmap?.codec.uppercased() ?? ""
        let clockRate = Int32(clamping: video.rtpmap?.clockRate ?? 90_000)
        log.info("Codec=\(codec, privacy: .private) clockRate=\(clockRate)")

        try await client.setupVideo()
        let stream = try await client.play()
        try Task.checkCancellation()
        log.info("PLAY ok, awaiting frames")

        // Race the pipeline against a sustained "no new picture" watchdog. This
        // catches both the initial connect-but-no-frames case (e.g., bad codec
        // path, no IDR ever sent) AND the mid-stream stall case (server stops
        // transmitting after N seconds — common on Reolink Home Hub channels).
        // Throwing here makes runSession() try again.
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { [weak self] in
                guard let self else { return }
                switch codec {
                case "H264":
                    try await self.runH264Pipeline(video: video, clockRate: clockRate, stream: stream)
                case "H265", "HEVC":
                    try await self.runH265Pipeline(video: video, clockRate: clockRate, stream: stream)
                default:
                    throw RTSPError.unsupportedCodec
                }
            }
            group.addTask { [weak self] in
                guard let self else { return }
                var lastCount = -1
                var idleSeconds = 0
                while !Task.isCancelled {
                    try await self.sleep(.seconds(1))
                    let (hasPicture, count) = await (self.state == .playing, self.enqueuedSampleCount)
                    // Without a picture, only the first frame counts.
                    let current = hasPicture ? count : min(count, 1)
                    if current != lastCount {
                        idleSeconds = 0
                        lastCount = current
                    } else {
                        idleSeconds += 1
                    }
                    if idleSeconds >= Int(Self.stallTimeout) {
                        log.error("Stream watchdog: no new samples in \(idleSeconds)s (last count=\(lastCount))")
                        throw !hasPicture && count > 0 ? RTSPError.unsupportedCodec : .stalled
                    }
                }
            }
            do {
                try await group.next()
            } catch {
                group.cancelAll()
                throw error
            }
            group.cancelAll()
        }
        throw RTSPError.interrupted(POSIXError(.ENOTCONN))
    }

    /// Maximum number of seconds without a first frame, then without a picture
    /// of it, then without any new sample, before we consider the stream
    /// stalled and try again.
    private nonisolated static let stallTimeout: TimeInterval = 6


    private func runH264Pipeline(
        video: MediaDescription,
        clockRate: Int32,
        stream: AsyncStream<RTPChannelMessage>
    ) async throws {
        let sets = video.h264ParameterSets
        let assembler = H264SampleBufferAssembler(
            initialSPS: sets?.sps,
            initialPPS: sets?.pps,
            clockRate: clockRate
        )
        var depacketizer = H264Depacketizer()
        for await message in stream {
            if Task.isCancelled { break }
            guard case .rtp(_, let packet) = message else { continue }
            let nals = depacketizer.depacketize(packet.payload)
            for nal in nals {
                // safe: per-NAL ingest — a malformed NAL drops one frame
                // but the next IDR re-syncs the decoder. Surfacing each
                // bad NAL would flood the user-visible error stream.
                if let sample = try? assembler.ingest(nalType: nal.nalType, bytes: nal.bytes, rtpTimestamp: packet.timestamp) {
                    enqueue(sample)
                }
            }
        }
    }

    private func runH265Pipeline(
        video: MediaDescription,
        clockRate: Int32,
        stream: AsyncStream<RTPChannelMessage>
    ) async throws {
        let sets = video.h265ParameterSets
        log.info("H265 paramSets vps=\(sets?.vps.count ?? 0) sps=\(sets?.sps.count ?? 0) pps=\(sets?.pps.count ?? 0)")
        let assembler = H265SampleBufferAssembler(
            initialVPS: sets?.vps,
            initialSPS: sets?.sps,
            initialPPS: sets?.pps,
            clockRate: clockRate
        )
        var depacketizer = H265Depacketizer()
        var loggedFirstNAL = false
        var loggedFirstSample = false
        for await message in stream {
            if Task.isCancelled { break }
            guard case .rtp(_, let packet) = message else { continue }
            let nals = depacketizer.depacketize(packet.payload)
            for nal in nals {
                if !loggedFirstNAL {
                    loggedFirstNAL = true
                    log.info("First H265 NAL type=\(nal.nalType) bytes=\(nal.bytes.count) keyframe=\(nal.isKeyframe)")
                }
                if nal.isKeyframe {
                    log.info("H265 keyframe NAL type=\(nal.nalType)")
                }
                do {
                    if let sample = try assembler.ingest(nalType: nal.nalType, bytes: nal.bytes, rtpTimestamp: packet.timestamp) {
                        if !loggedFirstSample {
                            loggedFirstSample = true
                            log.info("First H265 sample buffer enqueued")
                        }
                        enqueue(sample)
                    }
                } catch {
                    log.error("H265 assembler error: \(ConnectErrorDetail.codes(for: error), privacy: .public) nalType=\(nal.nalType)")
                }
            }
        }
    }

    private var didSetTimebase = false
    private var droppedSampleCount = 0
    private(set) var enqueuedSampleCount = 0

    /// 0.6.1 TTFF instrumentation. The state token is needed to call
    /// `endInterval(_:)` on the matching signposter.
    private var ttffSignpostID: OSSignpostID?
    private var ttffSignpostState: OSSignpostIntervalState?

    func enqueue(_ sample: CMSampleBuffer) {
        if !didSetTimebase {
            // Pin the layer's clock to the first sample's PTS so that the camera's
            // arbitrary RTP-timestamp-derived PTS values render in real time
            // instead of being queued for the distant future.
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            var timebase: CMTimebase?
            let status = CMTimebaseCreateWithSourceClock(
                allocator: kCFAllocatorDefault,
                sourceClock: CMClockGetHostTimeClock(),
                timebaseOut: &timebase
            )
            if status == noErr, let timebase {
                CMTimebaseSetTime(timebase, time: pts)
                CMTimebaseSetRate(timebase, rate: 1.0)
                displayLayer.controlTimebase = timebase
                log.info("Timebase pinned to first PTS \(pts.value)/\(pts.timescale)")
            } else {
                log.error("Timebase create failed status=\(status)")
            }
            didSetTimebase = true
        }

        // 0.5.1 — migrated from the direct
        // `AVSampleBufferDisplayLayer.{status, error, flush(),
        // isReadyForMoreMediaData, enqueue(_:)}` accessors that
        // Apple deprecated in macOS 15 / iOS 17 to the
        // `sampleBufferRenderer` shim. Same runtime behavior; same
        // compositor; just the supported surface. Our deployment
        // floor is macOS 27 / iOS 27 so the new accessor is
        // unconditionally available.
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed {
            log.error("DisplayLayer failed before enqueue: \(renderer.error.map(ConnectErrorDetail.codes) ?? "nil", privacy: .public). Flushing.")
            renderer.flush()
            didSetTimebase = false
        }
        guard renderer.isReadyForMoreMediaData else {
            droppedSampleCount += 1
            if droppedSampleCount == 1 || droppedSampleCount % 60 == 0 {
                log.error("DisplayLayer not ready; dropped \(self.droppedSampleCount) sample(s)")
            }
            return
        }
        renderer.enqueue(sample)
        enqueuedSampleCount += 1
        // Decoding takes a moment, so this is true from one of the next frames.
        if state == .connecting, displayLayer.isReadyForDisplay { state = .playing }

        // 0.6.1 TTFF — close the signpost on the first delivered
        // sample. Subsequent samples are no-ops because we clear the
        // state token after end.
        if let state = ttffSignpostState, let id = ttffSignpostID {
            ttffSignposter.endInterval("TTFF", state)
            ttffSignpostState = nil
            ttffSignpostID = nil
            log.info("TTFF first-sample signpost closed (id=\(id.rawValue))")
        }
        // Feed the same sample to a parallel VT session so we have a
        // decoded CVPixelBuffer available for snapshot. See the
        // `latestPixelBuffer` doc comment for why this is necessary —
        // tldr: AVSampleBufferDisplayLayer hides its decoded output.
        if keepsSnapshots { snapshotDecode(sample) }
        // Publish the decoded natural size once per stream. Used by the UI to
        // auto-mark dual-lens cameras (which produce stitched ~32:9 frames).
        if enqueuedSampleCount == 1, let fd = CMSampleBufferGetFormatDescription(sample) {
            let dims = CMVideoFormatDescriptionGetDimensions(fd)
            let size = CGSize(width: Int(dims.width), height: Int(dims.height))
            naturalSize = size
            uprightTurn = playingStream.uprightTurn(for: size)
            log.info("First decoded frame: \(dims.width)×\(dims.height)")
        }
        // Log first sample + every 60 thereafter so we can see continuous
        // forward progress in the log stream.
        if enqueuedSampleCount == 1 || enqueuedSampleCount % 60 == 0 {
            log.info("Enqueued \(self.enqueuedSampleCount) samples. status=\(renderer.status.rawValue) error=\(renderer.error.map(ConnectErrorDetail.codes) ?? "nil", privacy: .public)")
        }
    }

    // MARK: - Snapshot

    /// Capture the current live frame as a `CGImage`. Returns nil if
    /// there is no live frame (still connecting, the stream dropped,
    /// or VT session creation failed).
    ///
    /// Applies the rotation the host view is showing so the saved
    /// image matches what the user sees on screen.
    public func currentSnapshot() -> CGImage? {
        guard let pixelBuffer = latestPixelBuffer else { return nil }
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        if rotationDegrees != 0 {
            // CIImage rotates COUNTER-clockwise for positive radians;
            // our `rotationDegrees` is the clockwise angle applied to
            // the display layer. Flip the sign to keep them aligned.
            let radians = -CGFloat(rotationDegrees) * .pi / 180
            image = image.transformed(by: CGAffineTransform(rotationAngle: radians))
        }
        return snapshotCIContext.createCGImage(image, from: image.extent)
    }

    #if os(iOS) || os(visionOS)
    /// Convenience snapshot wrapper returning a `UIImage`. Caller is
    /// responsible for routing it to PhotoKit / share sheet / disk.
    public func currentSnapshotUIImage() -> UIImage? {
        guard let cg = currentSnapshot() else { return nil }
        return UIImage(cgImage: cg)
    }
    #elseif os(macOS)
    /// Convenience snapshot wrapper returning an `NSImage`.
    public func currentSnapshotNSImage() -> NSImage? {
        guard let cg = currentSnapshot() else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
    #endif

    // MARK: - Parallel snapshot decoder

    /// Feed a sample to the parallel VT session used to keep
    /// `latestPixelBuffer` fresh. Creates the session on first call
    /// (or whenever the format description changes — rare).
    private func snapshotDecode(_ sample: CMSampleBuffer) {
        guard let fd = CMSampleBufferGetFormatDescription(sample) else { return }
        // A lost decoder is replaced at a keyframe, the only place where a new
        // one can start. Making one takes several milliseconds, so one that is
        // lost again at once must not be replaced for every frame.
        let isKeyframe = sample.sampleAttachments.first?[.notSync] as? Bool != true
        if snapshotFormatDescription !== fd || (snapshotSession == nil && isKeyframe) {
            createSnapshotSession(formatDescription: fd)
        }
        guard let session = snapshotSession else { return }
        let decoder = ObjectIdentifier(session)
        let generation = pictureGeneration
        var infoFlagsOut = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sample,
            flags: [._EnableAsynchronousDecompression],
            infoFlagsOut: &infoFlagsOut
        ) { [weak self] status, _, imageBuffer, _, _ in
            if status == kVTInvalidSessionErr {
                Task { @MainActor [weak self] in self?.forgetSnapshotDecoder(decoder) }
            }
            // Callback fires on a private VT queue. Hop to MainActor
            // to update `latestPixelBuffer`, which @Observable expects
            // to be touched on the same isolation as the rest of the
            // class. CVPixelBuffer isn't Sendable under Swift 6 strict
            // concurrency, so wrap it in an @unchecked-Sendable box —
            // we don't mutate the buffer here, just hand the reference
            // to MainActor for storage.
            guard status == noErr, let imageBuffer else { return }
            let boxed = SendablePixelBuffer(buffer: imageBuffer)
            Task { @MainActor [weak self] in
                // A late frame from before the picture was removed isn't live.
                guard let self, generation == pictureGeneration else { return }
                latestPixelBuffer = boxed.buffer
            }
        }
        if status == kVTInvalidSessionErr { forgetSnapshotDecoder(decoder) }
        if status != noErr && enqueuedSampleCount <= 5 {
            log.debug("VT decode frame status=\(status) sample#=\(self.enqueuedSampleCount)")
        }
    }

    /// The system took the decoder away, as iOS does in the background. Its
    /// last picture isn't live any more. Does nothing if `decoder` was already
    /// replaced.
    private func forgetSnapshotDecoder(_ decoder: ObjectIdentifier) {
        guard let session = snapshotSession, ObjectIdentifier(session) == decoder else { return }
        pictureGeneration += 1
        snapshotSession = nil
        latestPixelBuffer = nil
    }

    private func createSnapshotSession(formatDescription: CMFormatDescription) {
        if let existing = snapshotSession {
            VTDecompressionSessionInvalidate(existing)
            snapshotSession = nil
        }
        // Kept even if this fails, so the next try is at a keyframe.
        snapshotFormatDescription = formatDescription
        // 32BGRA is the friendliest format for downstream CIImage →
        // CGImage conversion. The IOSurface attribute lets the
        // hardware decoder write directly into a Metal-compatible
        // buffer.
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()
        ]
        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDescription,
            decoderSpecification: nil,
            imageBufferAttributes: attrs as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &session
        )
        guard status == noErr, let session else {
            log.error("VTDecompressionSessionCreate failed: \(status)")
            return
        }
        // Don't insist on real-time playback — if the device is
        // overloaded, dropping snapshot decodes is fine. The display
        // layer's primary decode path is independent.
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanFalse)
        snapshotSession = session
    }
}
