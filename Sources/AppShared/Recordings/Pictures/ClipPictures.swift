import Foundation
import Network
import Observation

/// `clip` is the High file's name, also when the picture comes from the Low one.
struct ClipPictureRequest: Hashable, Sendable {
    let camera: UUID, channel: Int, clip: String
}

/// Decides when a clip's picture is loaded: only for clips on screen, one at a
/// time per camera or hub, and none while a clip plays.
@MainActor
@Observable
final class ClipPictures {

    enum Picture: Equatable {
        case ready(Data), waiting, none

        var isReady: Bool {
            if case .ready = self { true } else { false }
        }
    }

    /// The clip's address. Nil: no login, or not allowed for this camera.
    ///
    /// It must return promptly, because its camera's line and the removal of the camera
    /// wait for it. It must be nil for a camera that was removed, or a picture could
    /// bring its folder back. It never logs in and never wakes a battery camera.
    typealias Source = @MainActor () async -> URL?

    static let shared: ClipPictures = {
        let network = ClipPictureNetwork()
        let pictures = ClipPictures(
            cache: .shared,
            mayLoad: { network.mayLoad },
            extract: { try await ClipFrame.extract(from: $0, camera: $1).jpeg }
        )
        network.start { pictures.networkChanged() }
        return pictures
    }()

    /// Low costs less, but its picture is less sharp. Measuring on real cameras
    /// decides whether it stays.
    static let usesLowClip = true

    /// What shows until a clip has its own picture.
    @ObservationIgnored let lastPictures: LastPictures

    /// The pictures of the clips on screen, and of no others.
    private var pictures: [ClipPictureRequest: Picture] = [:]

    @ObservationIgnored private let cache: ThumbnailCache
    @ObservationIgnored private let mayLoad: @MainActor () -> Bool
    @ObservationIgnored private let extract: @Sendable (URL, UUID) async throws -> Data

    /// How many views show each clip. Two windows can show the same day.
    @ObservationIgnored private var views: [ClipPictureRequest: Int] = [:]
    @ObservationIgnored private var sources: [ClipPictureRequest: Source] = [:]
    /// Being looked up in the cache.
    @ObservationIgnored private var reading: Set<ClipPictureRequest> = []
    /// The clips that wait, per camera. All are on screen.
    @ObservationIgnored private var lines: [UUID: [ClipPictureRequest]] = [:]
    @ObservationIgnored private var loading: [UUID: (request: ClipPictureRequest, task: Task<Void, Never>)] = [:]
    /// Whose source changed while they were loading from the one before.
    @ObservationIgnored private var changed: Set<ClipPictureRequest> = []
    @ObservationIgnored private var failures: [ClipPictureRequest: Int] = [:]
    /// How many windows play each clip.
    @ObservationIgnored private var playing: [String: Int] = [:]

    init(
        cache: ThumbnailCache,
        mayLoad: @escaping @MainActor () -> Bool,
        extract: @escaping @Sendable (URL, UUID) async throws -> Data,
        lastPictures: LastPictures = LastPictures()
    ) {
        self.cache = cache
        self.lastPictures = lastPictures
        self.mayLoad = mayLoad
        self.extract = extract
    }

    func picture(for request: ClipPictureRequest) -> Picture {
        if let picture = pictures[request] { return picture }
        return hasGivenUp(on: request) ? Picture.none : Picture.waiting
    }

    /// Call it once for each view, and `disappeared` when that view goes.
    func appeared(_ request: ClipPictureRequest, source: @escaping Source) {
        views[request, default: 0] += 1
        sources[request] = source
        if case .ready = pictures[request] { return }

        let hasGivenUp = hasGivenUp(on: request)
        // Written out: a plain `.none` would remove the entry.
        pictures[request] = hasGivenUp ? Picture.none : Picture.waiting
        let isUnderWay = loading[request.camera]?.request == request || lines[request.camera]?.contains(request) == true
        if isUnderWay { return }
        // In line at once, so that the order on screen counts and not that of the cache's answers.
        if !hasGivenUp { lines[request.camera, default: []].append(request) }
        readCache(request)
    }

    /// Call it when a clip on screen can get its picture from somewhere else than before.
    /// One without a picture tries again, unless two tries have failed.
    func sourceChanged(_ request: ClipPictureRequest, source: @escaping Source) {
        guard views[request] != nil else { return }
        sources[request] = source
        if loading[request.camera]?.request == request {
            changed.insert(request)
        } else {
            tryAgain(request)
            startNext(on: request.camera)
        }
    }

    /// The person asked for everything again, so every clip on screen without a picture gets
    /// its tries back.
    func retryShown() {
        for request in views.keys {
            failures[request] = nil
            tryAgain(request)
        }
        startLines()
    }

    private func tryAgain(_ request: ClipPictureRequest) {
        guard pictures[request] == Picture.none, !hasGivenUp(on: request) else { return }
        pictures[request] = Picture.waiting
        lines[request.camera, default: []].append(request)
    }

    func disappeared(_ request: ClipPictureRequest) {
        guard let count = views[request] else { return }
        guard count == 1 else {
            views[request] = count - 1
            return
        }
        views[request] = nil
        sources[request] = nil
        pictures[request] = nil
        lines[request.camera]?.removeAll { $0 == request }
    }

    /// `true` once when a clip starts to load or play from the camera, `false` once when that ends.
    func setPlaying(_ clip: String, _ isPlaying: Bool) {
        let count = playing[clip, default: 0] + (isPlaying ? 1 : -1)
        playing[clip] = count > 0 ? count : nil
        startLines()
    }

    /// Call it when `mayLoad` may have changed. What isn't allowed anymore stops at
    /// once, and is loaded later.
    func networkChanged() {
        if mayLoad() {
            startLines()
        } else {
            for load in loading.values { load.task.cancel() }
        }
    }

    // MARK: - Removed cameras

    /// Removes a camera's saved pictures. One that is still loading is stopped
    /// first, or it would bring the camera's folder back.
    func purge(camera: UUID) async {
        lastPictures.forget { $0 == camera }
        await stop { $0 == camera }
        await cache.purge(camera: camera)
    }

    /// The same for every camera that isn't in `cameras`.
    func purge(keeping cameras: Set<UUID>) async {
        lastPictures.forget { !cameras.contains($0) }
        await stop { !cameras.contains($0) }
        await cache.purge(keeping: cameras)
    }

    private func stop(_ isRemoved: (UUID) -> Bool) async {
        for camera in lines.keys where isRemoved(camera) { lines[camera] = nil }
        for request in pictures.keys where isRemoved(request.camera) { pictures[request] = Picture.none }
        let stopped = loading.filter { isRemoved($0.key) }.map { $0.value.task }
        for task in stopped { task.cancel() }
        // It can be past the last check and writing already.
        for task in stopped { await task.value }
    }

    // MARK: - Loading

    /// Goes on wherever something waits.
    private func startLines() {
        for camera in lines.keys { startNext(on: camera) }
    }

    private var isPaused: Bool { !playing.isEmpty || !mayLoad() }

    /// Two tries, until the person refreshes or the app starts again.
    private func hasGivenUp(on request: ClipPictureRequest) -> Bool {
        failures[request, default: 0] >= 2
    }

    private func readCache(_ request: ClipPictureRequest) {
        guard reading.insert(request).inserted else { return }
        Task {
            let jpeg = await cache.read(camera: request.camera, channel: request.channel, clip: request.clip)
            reading.remove(request)
            if let jpeg {
                lines[request.camera]?.removeAll { $0 == request }
                show(.ready(jpeg), for: request)
            }
            startNext(on: request.camera)
        }
    }

    private func startNext(on camera: UUID) {
        guard loading[camera] == nil, let next = lines[camera]?.first, let source = sources[next],
              !reading.contains(next), !isPaused else { return }
        lines[camera]?.removeFirst()
        loading[camera] = (request: next, task: Task { await load(next, from: source) })
    }

    private func load(_ request: ClipPictureRequest, from source: Source) async {
        let url = await source()
        // Playing can have begun while the address was looked up.
        let isTooLate = url != nil && isPaused
        var jpeg: Data?
        if let url, !isTooLate, !Task.isCancelled {
            // safe: `extract` logs what went wrong, and the clip shows "No picture".
            jpeg = try? await extract(url, request.camera)
        }
        if let jpeg, !Task.isCancelled {
            await cache.write(jpeg, camera: request.camera, channel: request.channel, clip: request.clip)
        }
        loading[request.camera] = nil
        let hasChanged = changed.remove(request) != nil
        if isTooLate || Task.isCancelled {
            // Not a failure. Whoever still waits for it gets it later. After `stop`, nobody
            // does, unless the clip appeared again since.
            if pictures[request] == Picture.waiting {
                lines[request.camera, default: []].insert(request, at: 0)
                // It can have been saved just before it was canceled.
                readCache(request)
            }
        } else if let jpeg {
            failures[request] = nil
            show(.ready(jpeg), for: request)
        } else {
            // Without an address, the camera wasn't asked, so that doesn't use up a try.
            if url != nil { failures[request, default: 0] += 1 }
            show(.none, for: request)
            if hasChanged { tryAgain(request) }
        }
        startNext(on: request.camera)
    }

    /// Off screen, a picture isn't kept in memory.
    private func show(_ picture: Picture, for request: ClipPictureRequest) {
        if views[request] != nil { pictures[request] = picture }
    }
}

/// Whether the network may be used for clip pictures.
@MainActor
final class ClipPictureNetwork {
    private let monitor = NWPathMonitor()
    /// Nil until the first answer, which comes right after `start`.
    private var path: NWPath?

    var mayLoad: Bool {
        guard let path else { return false }
        return Self.allows(
            offline: path.availableInterfaces.isEmpty,
            lowDataMode: path.isConstrained,
            cellular: path.usesInterfaceType(.cellular),
            allowCellular: BackgroundDownloadPreferences.allowCellular
        )
    }

    /// `offline` means no network at all. A home network without internet is enough.
    static func allows(offline: Bool = false, lowDataMode: Bool, cellular: Bool, allowCellular: Bool) -> Bool {
        !offline && !lowDataMode && (!cellular || allowCellular)
    }

    func start(onChange: @escaping @MainActor () -> Void) {
        // Keeps itself alive, as `ClipPictures.shared` needs it until the app ends.
        monitor.pathUpdateHandler = { @Sendable [self] path in
            // On the main queue, as asked for below.
            MainActor.assumeIsolated {
                self.path = path
                onChange()
            }
        }
        monitor.start(queue: .main)
        // The person can allow cellular while clips wait on screen.
        _ = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: UserDefaults.standard, queue: nil
        ) { _ in
            Task { @MainActor in onChange() }
        }
    }
}
