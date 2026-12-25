import Foundation
import Observation
import ReolinkAPI

/// The engine of the clip that is open, which the strip can change. `ClipPictures` wait
/// while the camera is busy with it.
@MainActor
@Observable
final class ClipPlayback {
    /// Asks the camera where a clip is that wasn't needed until now.
    typealias Address = @MainActor (SearchFile) async throws -> URL

    private(set) var engine: RecordingPlaybackEngine?
    /// The quality that the camera is being asked for.
    private(set) var pending: RecordingQuality?
    /// For the speed of loading.
    private(set) var startedAt: Date?
    /// Counts what was asked for. Only the last matters.
    @ObservationIgnored private var requests = 0
    /// The clip that `setPlaying` was told about.
    @ObservationIgnored private var counted: PlayableRecording.ID?
    /// Only the newest observation counts.
    @ObservationIgnored private var observations = 0
    @ObservationIgnored private let setPlaying: @MainActor (PlayableRecording.ID, Bool) -> Void
    @ObservationIgnored private let keepsClip: Bool
    @ObservationIgnored private let pauseHasLasted: @MainActor () async -> Void

    /// `keepsClip` and `pauseHasLasted` are as in `RecordingPlaybackEngine`.
    init(
        setPlaying: @escaping @MainActor (PlayableRecording.ID, Bool) -> Void = { ClipPictures.shared.setPlaying($0, $1) },
        keepsClip: Bool = true,
        pauseHasLasted: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(1)) }
    ) {
        self.setPlaying = setPlaying
        self.keepsClip = keepsClip
        self.pauseHasLasted = pauseHasLasted
    }

    /// Does nothing when the clip is open already.
    func open(_ recording: PlayableRecording) {
        guard engine?.recording.id != recording.id else { return }
        leave()
        let engine = RecordingPlaybackEngine(recording: recording, keepsClip: keepsClip, pauseHasLasted: pauseHasLasted)
        self.engine = engine
        startedAt = Date()
        engine.start()
        count()
        guard let search = recording.lateLow else { return }
        Task { [weak engine] in
            if let low = await search.value { engine?.add(low: low) }
        }
    }

    func close() {
        leave()
        engine = nil
        startedAt = nil
        count()
    }

    /// - Returns: What to tell the person, if it failed and still matters.
    func choose(_ quality: RecordingQuality, address: Address) async -> String? {
        forgetRequests()
        guard let engine, quality != engine.currentQuality else { return nil }
        return await get(quality, for: engine, address: address) { engine.switchQuality(to: quality) }
    }

    /// Try Again. Returns the same as `choose`.
    func retry(address: Address) async -> String? {
        forgetRequests()
        guard let engine else { return nil }
        return await get(engine.recording.initialQuality, for: engine, address: address) { engine.start() }
    }

    /// Gets an address if there is none for `quality`, or if its file is gone from this device.
    /// - Returns: The clip that is open, ready to be loaded.
    func prepare(_ quality: RecordingQuality, address: Address) async throws -> PlayableRecording {
        guard let engine else { throw CancellationError() }
        if let file = try engine.recording.missingFile(for: quality) {
            let url = try await address(file)
            guard engine === self.engine else { throw CancellationError() }
            engine.add(quality, at: url)
        }
        return engine.recording
    }

    var state: ClipState {
        guard let engine else { return .loading }
        switch engine.status {
        case .idle, .loading: return .loading
        case .ready: return engine.player == nil ? .loading : .playing
        // Something is on its way again.
        case .failed(let message): return pending == nil ? .failed(message) : .loading
        }
    }

    var progress: ClipProgress {
        guard let engine else { return ClipProgress() }
        // What the failed try had loaded says nothing about the next one.
        if pending != nil, case .failed = engine.status { return ClipProgress() }
        return ClipProgress(
            received: engine.bytesReceived, total: engine.totalBytes, startedAt: startedAt, isComplete: engine.isFullyCached
        )
    }

    // MARK: - Internals

    /// The clip that is open closes.
    private func leave() {
        forgetRequests()
        engine?.recording.lateLow?.cancel()
        engine?.stop()
    }

    private func forgetRequests() {
        requests += 1
        pending = nil
    }

    private func get(
        _ quality: RecordingQuality, for engine: RecordingPlaybackEngine, address: Address, then play: () -> Void
    ) async -> String? {
        let request = requests
        pending = quality
        do {
            _ = try await prepare(quality, address: address)
            // Something else was asked for, or another clip is open.
            guard request == requests else { return nil }
            pending = nil
            startedAt = Date()
            play()
            return nil
        } catch {
            guard request == requests else { return nil }
            pending = nil
            return (error as? ClipProblem)?.text ?? ConnectFailureMessage.text(for: error)
        }
    }

    /// Tells `setPlaying` what has changed, now and whenever it changes again. Always in pairs.
    private func count() {
        observations += 1
        let observation = observations
        let now = withObservationTracking {
            engine.flatMap { $0.loadsFromCamera ? $0.recording.id : nil }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, observation == self.observations else { return }
                self.count()
            }
        }
        guard now != counted else { return }
        let before = counted
        counted = now
        // The new one first, so that no picture starts to load between the two.
        if let now { setPlaying(now, true) }
        if let before { setPlaying(before, false) }
    }
}
