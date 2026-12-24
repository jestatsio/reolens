import Foundation
import OSLog
import ReolinkAPI

private let log = Logger(subsystem: "com.reolens.app", category: "ptz")

/// Sends the moves of one session's cameras. A lost stop would leave a camera
/// turning, so a stop is tried up to three times. A move never is: by then the
/// finger can be up.
@MainActor
final class PTZSender {
    /// Which command came last on each channel.
    private var latest: [Int: UUID] = [:]
    private let sleep: @MainActor (Duration) async throws -> Void

    init(sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    func send(_ op: PtzOp, to channel: Int, request: @MainActor () async throws -> Void) async {
        let id = UUID()
        latest[channel] = id
        for attempt in 1...3 {
            do {
                try await request()
                return
            } catch {
                // Surface to UI later via an alert pipeline.
                log.warning("PTZ failed: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
                guard op == .stop, attempt < 3 else { return }
                // Another try would count as another refused login.
                if case ReolinkClientError.loginFailed = error { return }
                try? await sleep(.milliseconds(300))
                // It would stop the next press, which brings its own stop.
                guard latest[channel] == id else { return }
            }
        }
    }
}
