import Foundation

/// The line in front of one hub. It does one search at a time and refuses a second one,
/// so every search of the app waits here for the one before. Each `CameraSession` has its own.
///
/// Don't start a search from inside another one's `run`: it would wait for itself.
@MainActor
final class SearchLine {
    private struct Waiter {
        let id: UUID
        let isFirst: Bool
        let turn: CheckedContinuation<Void, any Error>
    }

    private var isTaken = false
    private var waiting: [Waiter] = []

    var waitingCount: Int { waiting.count }

    /// Runs `search` once those before it are done. Throws without running it when it was canceled.
    /// - Parameter first: Ahead of everything that waits, for a clip that the person has opened.
    func run<T: Sendable>(first: Bool = false, _ search: @MainActor () async throws -> T) async throws -> T {
        try await takeTurn(first: first)
        defer { endTurn() }
        // Canceled just as its turn came.
        try Task.checkCancellation()
        return try await search()
    }

    private func takeTurn(first: Bool) async throws {
        try Task.checkCancellation()
        guard isTaken else {
            isTaken = true
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (turn: CheckedContinuation<Void, any Error>) in
                // Canceled before it could stand in line, so nobody would take it out.
                if Task.isCancelled {
                    turn.resume(throwing: CancellationError())
                    return
                }
                let place = (first ? waiting.firstIndex(where: { !$0.isFirst }) : nil) ?? waiting.endIndex
                waiting.insert(Waiter(id: id, isFirst: first, turn: turn), at: place)
            }
        } onCancel: {
            Task { @MainActor in self.leave(id) }
        }
    }

    /// Does nothing for one whose turn has come.
    private func leave(_ id: UUID) {
        guard let place = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: place).turn.resume(throwing: CancellationError())
    }

    private func endTurn() {
        // Handed over directly, so that nobody new slips in between.
        if waiting.isEmpty { isTaken = false } else { waiting.removeFirst().turn.resume() }
    }
}

extension RecordingsSearchOutcome {
    /// Asks once more, after a wait, when the hub was busy: another app, or a search that
    /// this one has given up on, can still keep it at work.
    @MainActor
    static func askingTwice(
        waitWhileBusy: @MainActor () async -> Void, _ search: @MainActor () async -> RecordingsSearchOutcome
    ) async -> RecordingsSearchOutcome {
        let answer = await search()
        guard case .busy = answer, !Task.isCancelled else { return answer }
        await waitWhileBusy()
        guard !Task.isCancelled else { return answer }
        return await search()
    }
}
