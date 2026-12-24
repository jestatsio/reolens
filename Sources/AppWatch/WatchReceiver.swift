#if os(watchOS)
import ReolinkAPI
import WatchConnectivity

@MainActor
final class WatchReceiver: NSObject {
    private let model: WatchModel
    init(model: WatchModel) { self.model = model }

    func start() {
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    nonisolated private func deliver(_ context: [String: Any]) {
        let data = context[WatchPayload.contextKey] as? Data
        Task { @MainActor in model.apply(data) }
    }
}

extension WatchReceiver: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) {
        if let error {
            log.error("Can't connect to the iPhone: \(error.localizedDescription, privacy: .public)")
        }
        deliver(session.receivedApplicationContext)
    }
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        deliver(context)
    }
}
#endif
