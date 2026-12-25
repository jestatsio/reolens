#if os(iOS)
import Foundation
import OSLog
import ReolinkAPI
import WatchConnectivity

private let log = Logger(subsystem: "com.reolens.Reolens", category: "WatchLink")

/// Sends camera names, small pictures and recent events to the paired Watch. The
/// system keeps the last package and delivers it when the Watch app runs.
/// iPhone only: a Mac or iPad has no Watch.
@MainActor
public final class WatchLink: NSObject {
    public static let shared = WatchLink()

    private weak var store: CameraStore?
    private var waiting: Task<Void, Never>?

    /// - Parameter store: The user's own, never the demo's.
    public func start(store: CameraStore) {
        guard WCSession.isSupported() else { return }
        self.store = store
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// At most one package every 5 seconds.
    public func sendSoon() {
        guard store != nil, waiting == nil else { return }
        waiting = Task {
            try? await Task.sleep(for: .seconds(5))
            waiting = nil
            await send()
        }
    }

    public func send() async {
        // A list that can't be read would look like one without cameras.
        guard let store, !store.listIsUnreadable else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        let cameras = store.cameras
        let connected = store.sessions.filter { $0.value.status == .connected }.mapValues(\.namedChannels)
        let last = session.applicationContext[WatchPayload.contextKey] as? Data
        let data = await Task.detached(priority: .utility) {
            try? WatchPayloadBuilder.make(
                cameras: cameras, connected: connected, previous: last.flatMap { try? WatchPayload(encoded: $0) },
                snapshots: SharedContainer.readLatestSnapshots(), events: SharedContainer.readRecentMotionEvents()
            ) { shot in
                guard let name = shot.imageRelativePath, let folder = SharedContainer.snapshotImagesDirectory,
                      let jpeg = try? Data(contentsOf: folder.appending(path: name)) else { return nil }
                return WatchPayloadBuilder.shrink(jpeg)
            }.encoded()
        }.value
        // A camera removed meanwhile must not come back on the Watch.
        guard store.cameras == cameras else { return sendSoon() }
        guard let data, data != last else { return }
        do {
            try session.updateApplicationContext([WatchPayload.contextKey: data])
            log.info("Sent \(data.count, privacy: .public) bytes to the Watch")
        } catch {
            log.warning("Watch update failed: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
        }
    }
}

extension CameraSession {
    /// Named as in the app's own list, where one camera alone has the name the user gave it.
    fileprivate var namedChannels: [ChannelStatus] {
        guard liveChannels.count == 1, let only = liveChannels.first else { return liveChannels }
        return [ChannelStatus(channel: only.channel, name: entry.displayName, online: only.online, typeInfo: nil, uid: only.uid)]
    }
}

extension WatchLink: WCSessionDelegate {
    nonisolated public func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?
    ) {
        Task { @MainActor in await send() }
    }

    nonisolated public func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in await send() }
    }

    nonisolated public func sessionDidBecomeInactive(_ session: WCSession) {}

    /// The user switched to another Watch.
    nonisolated public func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }
}
#endif
