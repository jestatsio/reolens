import Foundation
import Observation

/// When the controls over the video are there. They go 5 seconds after the last
/// use, and never during one.
@MainActor
@Observable
final class ControlsFade {
    enum Use: Hashable { case moving, talking, pointing }

    private(set) var isShown = true
    private var uses: Set<Use> = []
    @ObservationIgnored private var lastUse: ContinuousClock.Instant
    /// Whether there is a pointer over the video. A finger isn't one.
    @ObservationIgnored var hasPointer = false
    @ObservationIgnored private let now: @MainActor () -> ContinuousClock.Instant
    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void

    init(now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
         sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.now = now
        self.sleep = sleep
        lastUse = now()
    }

    var isInUse: Bool { !uses.isEmpty }

    func show() {
        lastUse = now()
        if !isShown { isShown = true }
    }

    /// A tap on the video. With a pointer it only shows them: the next move
    /// of the pointer would bring them back anyway.
    func tap() {
        if isShown, !hasPointer, !isInUse { isShown = false } else { show() }
    }

    func keep(_ use: Use, _ isOn: Bool) {
        guard uses.contains(use) != isOn else { return }
        lastUse = now()
        if isOn { uses.insert(use) } else { uses.remove(use) }
    }

    /// Runs again after each use.
    func hideWhenUnused() async {
        lastUse = now()
        while isShown, !isInUse {
            let left = Duration.seconds(5) - (now() - lastUse)
            if left <= .zero {
                isShown = false
                return
            }
            do { try await sleep(left) } catch { return }
        }
    }
}
