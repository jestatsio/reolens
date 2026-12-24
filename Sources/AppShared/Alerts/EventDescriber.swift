import CoreGraphics
import Foundation
import OSLog
import ReolinkAPI

private let log = Logger(subsystem: "com.reolens.Reolens", category: "Descriptions")

/// Reads one picture. `OnDeviceModel` in the app, a fake in tests.
public protocol PictureReader: Sendable {
    func read(_ picture: CGImage, tag: String) async throws -> PictureReading
}

/// Asks the model about one picture at a time, in the order they came.
/// Whatever goes wrong, the answer is nil: no sentence.
public actor EventDescriber {
    private let reader: any PictureReader
    private let isOn: @Sendable () -> Bool
    private let waitingLimit: Int
    private let callLimit: Duration

    private var isBusy = false
    /// Pictures waiting for their turn, oldest first. Resumed with false
    /// when the caller was canceled.
    private(set) var waiting: [(id: UUID, turn: CheckedContinuation<Bool, Never>)] = []

    /// - Parameters:
    ///   - waitingLimit: how many pictures may wait. One more gets nil at once.
    ///   - callLimit: when to give up on a stuck model call.
    public init(
        reader: any PictureReader,
        isOn: @escaping @Sendable () -> Bool,
        waitingLimit: Int = 8,
        callLimit: Duration = .seconds(20)
    ) {
        self.reader = reader
        self.isOn = isOn
        self.waitingLimit = waitingLimit
        self.callLimit = callLimit
    }

    /// A sentence that may be shown, or nil.
    public func sentence(for picture: CGImage, detection: DetectionType) async -> String? {
        guard let tag = DescriptionRule.promptTag(for: detection), isOn(), await takeTurn() else { return nil }
        defer { endTurn() }
        guard isOn(), !Task.isCancelled else { return nil }

        // Its own task, so a call that ignores cancellation is left behind
        // instead of holding up the next picture.
        let call = Task { [reader, isOn] () -> PictureReading? in
            guard isOn(), !Task.isCancelled else { return nil }
            do {
                return try await reader.read(picture, tag: tag)
            } catch {
                // Only the type: the error itself can quote the prompt or the answer.
                log.info("No description: \(String(describing: type(of: error)), privacy: .public)")
                return nil
            }
        }
        defer { call.cancel() }
        guard let reading = await Deadline.value(of: call, within: callLimit), isOn() else { return nil }
        return DescriptionRule.sentence(reading, for: detection)
    }

    /// False when too many wait already, or when the caller is canceled while waiting.
    private func takeTurn() async -> Bool {
        guard isBusy else {
            isBusy = true
            return true
        }
        guard waiting.count < waitingLimit else { return false }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { turn in
                if Task.isCancelled { turn.resume(returning: false) } else { waiting.append((id, turn)) }
            }
        } onCancel: {
            Task { await self.stopWaiting(id) }
        }
    }

    private func stopWaiting(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).turn.resume(returning: false)
    }

    /// Hands the turn to the oldest waiting picture. `isBusy` stays true
    /// then, so nobody can slip in between.
    private func endTurn() {
        if waiting.isEmpty { isBusy = false } else { waiting.removeFirst().turn.resume(returning: true) }
    }
}

enum Deadline {
    /// The task's value, or nil at the limit or when the caller is canceled.
    /// The task keeps running. A task group would wait for it.
    static func value<Value: Sendable>(
        of task: Task<Value?, Never>, within limit: Duration, clock: some Clock<Duration> = ContinuousClock()
    ) async -> Value? {
        let end = clock.now.advanced(by: limit)
        let (values, first) = AsyncStream<Value?>.makeStream(bufferingPolicy: .bufferingOldest(1))
        Task { first.yield(await task.value) }
        let timer = Task {
            // Without a tolerance of zero the system woke it up to 0.3 seconds late.
            try? await Task.sleep(until: end, tolerance: .zero, clock: clock)
            first.yield(nil)
        }
        defer { timer.cancel() }
        for await value in values { return value }
        return nil
    }
}
