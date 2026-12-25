import Foundation
import Observation
import ReolinkAPI

/// The engine of the clip that is open. The strip can change the clip, and only while one
/// is open do `ClipPictures` wait.
@MainActor
@Observable
final class ClipPlayback {
    private(set) var engine: RecordingPlaybackEngine?
    /// For the speed of loading.
    private(set) var startedAt: Date?
    /// Counts what was picked in the quality menu. Only the last pick matters.
    @ObservationIgnored private var picks = 0
    @ObservationIgnored private let setPlaying: @MainActor (PlayableRecording.ID, Bool) -> Void

    init(
        setPlaying: @escaping @MainActor (PlayableRecording.ID, Bool) -> Void = { ClipPictures.shared.setPlaying($0, $1) }
    ) {
        self.setPlaying = setPlaying
    }

    /// Does nothing when the clip is open already.
    func open(_ recording: PlayableRecording) {
        guard engine?.recording.id != recording.id else { return }
        // Before the last one ends, so that no picture starts to load between the two.
        setPlaying(recording.id, true)
        close()
        engine = RecordingPlaybackEngine(recording: recording)
        start()
    }

    /// Also for Try Again.
    func start() {
        startedAt = Date()
        engine?.start()
    }

    /// - Parameter address: Asks the camera, when its Low clip wasn't needed until now.
    func choose(_ quality: RecordingQuality, address: @MainActor (SearchFile) async -> URL?) async {
        picks += 1
        let pick = picks
        guard let engine, quality != engine.currentQuality else { return }
        if quality == .low, engine.recording.lowQuality == nil {
            guard let file = engine.recording.lowOnCamera, let url = await address(file),
                  pick == picks, engine === self.engine else { return }
            engine.addLow(at: url)
        }
        startedAt = Date()
        engine.switchQuality(to: quality)
    }

    func close() {
        guard let engine else { return }
        engine.stop()
        self.engine = nil
        startedAt = nil
        setPlaying(engine.recording.id, false)
    }

    var progress: ClipProgress {
        guard let engine else { return ClipProgress() }
        return ClipProgress(
            received: engine.bytesReceived, total: engine.totalBytes, startedAt: startedAt, isComplete: engine.isFullyCached
        )
    }
}
