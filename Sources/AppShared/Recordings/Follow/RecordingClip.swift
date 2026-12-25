import AVFoundation
import Foundation
import Observation
import OSLog
import ReolinkAPI

private let log = Logger(subsystem: "com.reolens.app", category: "follow")

/// One part of one file, to be shown on the large video.
struct FollowStop: Hashable, Sendable {
    let camera: CameraChannelKey, file: SearchFile, from: Date
    var until: Date
    /// The motion in it. Nil in a quiet part.
    var span: MotionSpan?
}

enum FollowClipState: Equatable {
    /// `paused` also means ready to play. `waiting` is waiting for more video.
    case loading, paused, playing, waiting, ended, failed
}

@MainActor
protocol FollowClip: AnyObject {
    var state: FollowClipState { get }
    /// Seconds into the file.
    var position: TimeInterval { get }
    func play()
    func pause()
    /// For good. It deletes what was loaded.
    func close()
}

/// A stop that plays from its camera. It waits, paused, on its first picture.
@MainActor
@Observable
final class RecordingClip: FollowClip {
    private var engine: RecordingPlaybackEngine?
    private var hasNoAddress = false
    @ObservationIgnored private var isClosed = false
    /// Where it starts, in seconds into the file.
    @ObservationIgnored private let start: TimeInterval

    /// - Parameter address: Asked for each clip, because the login token in it may need renewing.
    init(
        _ stop: FollowStop, cameraName: String, quality: RecordingQuality,
        address: @escaping @MainActor () async throws -> URL
    ) {
        let start = stop.from.timeIntervalSince(stop.file.startDate ?? stop.from)
        self.start = start
        Task { [weak self] in
            do {
                let url = try await address()
                self?.open(url, stop, cameraName: cameraName, quality: quality)
            } catch {
                log.info("No address for a clip: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
                self?.hasNoAddress = true
            }
        }
    }

    private func open(_ url: URL, _ stop: FollowStop, cameraName: String, quality: RecordingQuality) {
        guard !isClosed else { return }
        let variant = PlayableRecording.Variant(url: url, file: stop.file)
        let engine = RecordingPlaybackEngine(
            recording: PlayableRecording(
                id: stop.file.name, displayName: cameraName,
                cameraID: stop.camera.deviceID, cameraName: cameraName, channel: stop.camera.channel,
                startDate: stop.file.startDate, endDate: stop.file.endDate,
                highQuality: quality == .high ? variant : nil, lowQuality: quality == .low ? variant : nil,
                initialQuality: quality),
            startsAt: start, playsAtOnce: false, keepsClip: false)
        engine.start()
        // The system would hold on to one clip while the walk goes on.
        engine.player?.allowsExternalPlayback = false
        self.engine = engine
    }

    var player: AVPlayer? { engine?.player }

    var state: FollowClipState {
        if hasNoAddress { return .failed }
        guard let engine else { return .loading }
        switch engine.status {
        case .idle, .loading: return .loading
        case .failed: return .failed
        case .ready: break
        }
        guard let player = engine.player, player.currentItem?.status != .failed else { return .failed }
        switch player.timeControlStatus {
        case .playing: return .playing
        case .waitingToPlayAtSpecifiedRate: return .waiting
        default: return engine.duration > 0 && engine.duration - position < 0.3 ? .ended : .paused
        }
    }

    var position: TimeInterval {
        guard let engine, engine.status != .loading,
              let seconds = engine.player?.currentTime().seconds, seconds.isFinite else { return start }
        return seconds
    }

    func play() { engine?.player?.play() }
    func pause() { engine?.player?.pause() }

    func close() {
        isClosed = true
        engine?.stop()
        engine = nil
    }
}
