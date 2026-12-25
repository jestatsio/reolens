import Foundation
import Observation
import ReolinkAPI

/// Plays one camera after another: whichever saw motion next. `tick()` does all the work,
/// four times a second. `FollowOrder` decides what comes next.
///
/// At most two clips are open, the one on screen and the next. The one on screen stays
/// until the next one has a picture.
@MainActor
@Observable
final class FollowPlayer {
    typealias Camera = CameraChannelKey

    struct Loaded {
        var stop: FollowStop
        let clip: any FollowClip
    }

    /// How long before the end of a motion the next clip loads.
    static let loadAhead: TimeInterval = 15
    /// How long a picture may stand still.
    static let giveUp: Duration = .seconds(10)
    /// How far from an alert its motion may be.
    private static let nearAlert: TimeInterval = 300

    private(set) var rows: [FollowRow]
    private(set) var current: Loaded?
    private(set) var next: Loaded?
    private(set) var time: Date
    /// The camera whose clip was left out, until the clip on screen ends.
    private(set) var skipped: Camera?
    /// False while it stays on one camera.
    private(set) var isFollowing = true
    private(set) var isPaused = false
    /// `next` should be on screen already.
    private(set) var isWaiting = false
    /// Nothing more to show, for now.
    private(set) var isFinished = false

    @ObservationIgnored private let alertCamera: Camera?
    @ObservationIgnored private let makeClip: @MainActor (FollowStop) -> any FollowClip
    @ObservationIgnored private let clock: @MainActor () -> ContinuousClock.Instant

    /// All motion, in the order of `FollowOrder`.
    @ObservationIgnored private var spans: [MotionSpan]
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var isClosed = false
    /// What comes next is sought from here: the end of the clip on screen, or where a jump goes.
    @ObservationIgnored private var place: (camera: Camera?, time: Date)
    /// When the picture last moved, or didn't have to.
    @ObservationIgnored private var movedAt: ContinuousClock.Instant
    @ObservationIgnored private var lastPosition: TimeInterval?
    /// `next` is where somebody jumped to, or a second try. Newer motion doesn't replace it.
    @ObservationIgnored private var nextIsFixed = false
    @ObservationIgnored private var nextIsRetry = false
    @ObservationIgnored private var currentIsRetry = false

    /// Clips that didn't load, and cameras whose clips failed twice in a row.
    @ObservationIgnored private var failedStops: [FollowStop] = []
    @ObservationIgnored private var failures: [Camera: Int] = [:]
    @ObservationIgnored private var leftOut: Set<Camera> = []

    /// - Parameter alertCamera: Starts with its motion nearest to `time`.
    init(
        cameras: [Camera], at time: Date, alertCamera: Camera? = nil,
        makeClip: @escaping @MainActor (FollowStop) -> any FollowClip,
        clock: @escaping @MainActor () -> ContinuousClock.Instant = { .now }
    ) {
        rows = cameras.map { FollowRow(camera: $0) }
        spans = []
        self.time = time
        self.alertCamera = alertCamera
        self.makeClip = makeClip
        self.clock = clock
        place = (nil, time)
        movedAt = clock()
    }

    // MARK: - What the cameras say

    /// A row that couldn't be loaded again doesn't replace what is known.
    func update(_ row: FollowRow) {
        guard !isClosed, let index = rows.firstIndex(where: { $0.camera == row.camera }),
              !(row.state == .failed && rows[index].state == .ready) else { return }
        rows[index] = row
        // A clip that the camera was still saving is another one by now.
        failedStops.removeAll { $0.camera == row.camera && !row.files.contains($0.file) }
        spans = FollowOrder.sorted(rows.map(\.spans))
        guard hasStarted else { return }
        if isFinished {
            jump()
        } else {
            checkNext()
        }
    }

    // MARK: - Every quarter of a second

    func tick() {
        guard !isClosed, !isFinished else { return }
        guard hasStarted else {
            if !isPaused { start() }
            return
        }
        if !isWaiting { watch() }
        if isWaiting { showNext() }
    }

    private func start() {
        if let alertCamera, let row = rows.first(where: { $0.camera == alertCamera }), row.state != .loading,
           let span = row.spans.min(by: { distance(to: $0) < distance(to: $1) }), distance(to: span) <= Self.nearAlert {
            return go(to: stop(for: span, from: span.start))
        }
        let hasWaited = clock() - movedAt > Self.giveUp
        guard rows.allSatisfy({ $0.state != .loading }) || (hasWaited && !spans.isEmpty) else { return }
        hasStarted = true
        jump()
    }

    private func distance(to span: MotionSpan) -> TimeInterval {
        max(0, span.start.timeIntervalSince(time), time.timeIntervalSince(span.end))
    }

    /// Looks at the clip on screen.
    private func watch() {
        guard let current else { return }
        let state = current.clip.state
        // A clip can start up to one key frame early, where Next would find its own motion again.
        if state != .failed { time = max(current.stop.from, date(of: current)) }
        if isPaused {
            movedAt = clock()
            return
        }
        if current.clip.position != lastPosition {
            lastPosition = current.clip.position
            movedAt = clock()
        }
        if state == .failed { return playAgain(current) }
        if state == .ended || time >= current.stop.until {
            skipped = nil
            return jump()
        }
        if state == .paused {
            // The system did that: a call, or headphones taken out.
            isPaused = true
            return
        }
        if clock() - movedAt > Self.giveUp { return playAgain(current) }
        if current.stop.until.timeIntervalSince(time) <= Self.loadAhead { loadNext() }
    }

    private func date(of loaded: Loaded) -> Date {
        (loaded.stop.file.startDate ?? loaded.stop.from) + loaded.clip.position
    }

    /// Loads what comes next while the clip on screen still plays.
    private func loadNext() {
        while true {
            if let next {
                guard next.clip.state == .failed else { return }
                skip(next)
            }
            guard let stop = nextStop() else { return }
            open(stop)
        }
    }

    /// The clip on screen broke. It played before, so it gets one more try, with a new address.
    private func playAgain(_ broken: Loaded) {
        closeNext()
        place = (broken.stop.camera, time)
        if currentIsRetry {
            note(broken.stop)
        } else {
            open(FollowStop(camera: broken.stop.camera, file: broken.stop.file, from: time,
                            until: broken.stop.until, span: broken.stop.span), isFixed: true, isRetry: true)
        }
        jump()
    }

    // MARK: - From one clip to the next

    /// Leaves the clip on screen as soon as `next` has a picture.
    private func jump() {
        current?.clip.pause()
        isWaiting = true
        isFinished = false
        movedAt = clock()
        showNext()
    }

    private func showNext() {
        while isWaiting {
            guard let waiting = next else {
                // Play asks again.
                if isPaused { return }
                guard let stop = nextStop() else { return finish() }
                open(stop)
                movedAt = clock()
                continue
            }
            let state = waiting.clip.state
            guard state == .failed || state == .loading else { return swap(to: waiting) }
            if isPaused {
                movedAt = clock()
                return
            }
            guard state == .failed || clock() - movedAt > Self.giveUp else { return }
            skip(waiting)
        }
    }

    private func finish() {
        isWaiting = false
        isPaused = false
        isFinished = true
    }

    private func swap(to loaded: Loaded) {
        current?.clip.close()
        current = loaded
        currentIsRetry = nextIsRetry
        forgetNext()
        failures[loaded.stop.camera] = nil
        leftOut.remove(loaded.stop.camera)
        place = (loaded.stop.camera, loaded.stop.until)
        time = loaded.stop.from
        lastPosition = loaded.clip.position
        movedAt = clock()
        isWaiting = false
        if !isPaused { loaded.clip.play() }
    }

    private func open(_ stop: FollowStop, isFixed: Bool = false, isRetry: Bool = false) {
        next = Loaded(stop: stop, clip: makeClip(stop))
        nextIsFixed = isFixed
        nextIsRetry = isRetry
    }

    private func closeNext() {
        next?.clip.close()
        forgetNext()
    }

    private func forgetNext() {
        next = nil
        nextIsFixed = false
        nextIsRetry = false
    }

    private func skip(_ loaded: Loaded) {
        closeNext()
        note(loaded.stop)
        movedAt = clock()
    }

    private func note(_ stop: FollowStop) {
        failedStops.append(stop)
        skipped = stop.camera
        failures[stop.camera, default: 0] += 1
        // One dead camera must not stop the walk.
        if failures[stop.camera, default: 0] >= 2 { leftOut.insert(stop.camera) }
    }

    /// Gives this camera, or all, another chance.
    private func forgive(_ camera: Camera? = nil) {
        guard let camera else {
            failedStops = []
            failures = [:]
            leftOut = []
            return
        }
        failedStops.removeAll { $0.camera == camera }
        failures[camera] = nil
        leftOut.remove(camera)
    }

    // MARK: - What comes next

    private func nextStop() -> FollowStop? {
        guard isFollowing else {
            guard let camera = place.camera, !leftOut.contains(camera) else { return nil }
            let failed = Set(failedStops.filter { $0.camera == camera }.map(\.file.name))
            return stop(on: camera, at: place.time, without: failed)
        }
        let failed = Set(failedStops.compactMap(\.span?.id))
            .union(leftOut.isEmpty ? [] : spans.filter { leftOut.contains($0.camera) }.map(\.id))
        return FollowOrder.next(after: place.camera, at: place.time, in: spans, without: failed)
            .map { stop(for: $0, from: max(place.time, $0.start)) }
    }

    /// While it stays on a camera, a stop goes on to the end of its file.
    private func stop(for span: MotionSpan, from: Date) -> FollowStop {
        FollowStop(camera: span.camera, file: span.file, from: from,
                   until: isFollowing ? span.end : span.file.endDate ?? span.end, span: span)
    }

    /// The camera's file at that time, or else its next one.
    private func stop(on camera: Camera, at date: Date, without failed: Set<String> = []) -> FollowStop? {
        guard let row = rows.first(where: { $0.camera == camera }) else { return nil }
        for file in row.files where !failed.contains(file.name) {
            guard let start = file.startDate, let end = file.endDate, end > date, end > start else { continue }
            let from = max(start, date)
            return FollowStop(camera: camera, file: file, from: from, until: end, span: motion(in: file, at: from, of: row))
        }
        return nil
    }

    private func motion(in file: SearchFile, at date: Date, of row: FollowRow) -> MotionSpan? {
        row.spans.first { $0.file.name == file.name && $0.start <= date && date < $0.end }
    }

    /// Closes the next clip if it isn't the right one anymore.
    private func checkNext() {
        guard let loaded = next, !nextIsFixed else { return }
        if let stop = nextStop(), isSame(stop, loaded.stop) {
            next?.stop = stop
        } else {
            closeNext()
        }
    }

    private func isSame(_ one: FollowStop, _ other: FollowStop) -> Bool {
        one.camera == other.camera && one.file.name == other.file.name && one.from == other.from
    }

    // MARK: - Buttons

    func togglePause() {
        guard !isClosed, !isFinished else { return }
        isPaused.toggle()
        movedAt = clock()
        if isPaused {
            current?.clip.pause()
        } else if isWaiting {
            // What didn't load meanwhile gets a new start.
            if let waiting = next, waiting.clip.state == .loading || waiting.clip.state == .failed {
                let isFixed = nextIsFixed, isRetry = nextIsRetry
                closeNext()
                open(waiting.stop, isFixed: isFixed, isRetry: isRetry)
            }
            showNext()
        } else {
            current?.clip.play()
        }
    }

    /// For when nobody watches: pauses, and stops all loading.
    func rest() {
        guard !isClosed, !isFinished else { return }
        isPaused = true
        current?.clip.pause()
        closeNext()
    }

    func close() {
        isClosed = true
        current?.clip.close()
        current = nil
        closeNext()
    }

    /// Stays on `camera`, quiet parts too. Without a recording from then on, nothing changes.
    func stay(on camera: Camera, at date: Date) {
        guard !isClosed, let found = stop(on: camera, at: date) else { return }
        forgive(camera)
        isFollowing = false
        if let current, isOnScreen, current.stop.camera == camera, abs(date.timeIntervalSince(time)) < 1 {
            keep(until: current.stop.file.endDate ?? current.stop.until, span: current.stop.span)
        } else {
            go(to: found)
        }
    }

    /// Goes on with whichever camera sees motion next.
    func follow() {
        guard !isClosed else { return }
        forgive()
        isFollowing = true
        if let current, isOnScreen, let row = rows.first(where: { $0.camera == current.stop.camera }),
           let span = motion(in: current.stop.file, at: time, of: row) {
            keep(until: span.end, span: span)
        } else {
            goToMotion(from: time)
        }
    }

    /// Keeps following, or stays on the same camera.
    func seek(to date: Date) {
        guard !isClosed else { return }
        if isFollowing {
            goToMotion(from: date)
        } else if let camera = place.camera {
            stay(on: camera, at: date)
        }
    }

    func nextMotion() {
        guard let span = choices.first(where: { $0.start > reached }) else { return }
        go(to: stop(for: span, from: span.start))
    }

    func previousMotion() {
        guard let span = FollowOrder.previous(before: reached, in: choices) else { return }
        go(to: stop(for: span, from: span.start))
    }

    /// The motion that Next and Previous go to.
    private var choices: [MotionSpan] {
        guard !isClosed else { return [] }
        return isFollowing ? spans.filter { !leftOut.contains($0.camera) } : spans.filter { $0.camera == place.camera }
    }

    /// Where a jump that still loads goes, so that pressing Next again goes one further.
    private var reached: Date { isWaiting ? next?.stop.from ?? time : time }

    private var isOnScreen: Bool { !isWaiting && !isFinished && current?.clip.state != .failed }

    private func keep(until: Date, span: MotionSpan?) {
        current?.stop.until = until
        current?.stop.span = span
        place.time = until
        checkNext()
    }

    private func goToMotion(from date: Date) {
        hasStarted = true
        place = (current?.stop.camera ?? place.camera, date)
        if let stop = nextStop() { return go(to: stop) }
        current?.clip.pause()
        closeNext()
        time = date
        finish()
    }

    private func go(to stop: FollowStop) {
        hasStarted = true
        skipped = nil
        if let next, isSame(stop, next.stop), next.clip.state != .failed {
            self.next?.stop = stop
        } else {
            closeNext()
            open(stop)
        }
        nextIsFixed = true
        place = (stop.camera, stop.from)
        jump()
    }
}
