#if os(macOS)
import Foundation
import OSLog

/// 0.7.0 — drives the Hub-offline heartbeat on the macOS side. While
/// this Mac is the designated Reolens Hub it writes a `HubStatus` record
/// every ~5 minutes (plus immediately on start and on app-active), so
/// the user's other devices can tell the always-on listener is alive.
/// On a graceful stop it writes one final record marked
/// `relayPublisherEnabled = false`, which lets receivers show a neutral
/// "Hub role off" instead of an alarming "offline".
///
/// macOS-only: only a Mac is ever the Hub. The receiving/reading side
/// (`CloudKitHubStatusReader`, `HubHealth`) is cross-platform.
@MainActor
public final class HubHeartbeatWriter {
    public static let shared = HubHeartbeatWriter()

    /// 5-minute cadence. The receiver's staleness threshold is 3× this,
    /// so one or two missed beats (CloudKit propagation lag, brief sleep)
    /// don't trip a false "offline".
    private static let interval: Duration = .seconds(300)

    private let publisher = CloudKitHubStatusPublisher()
    private var timer: Task<Void, Never>?
    /// This Mac's cameras, whose old alerts it deletes. None until `start`.
    private var cameras: @MainActor () -> Set<UUID> = { [] }
    private let log = Logger(subsystem: "com.reolens.Reolens", category: "HubStatus")

    private init() {}

    /// Begin periodic heartbeats: an immediate beat, then every interval.
    /// `cameras` is asked for this Mac's cameras after each one, to delete
    /// their old alerts (`AlertCleanup`).
    public func start(cameras: @escaping @MainActor () -> Set<UUID>) {
        self.cameras = cameras
        beatNow()
        timer?.cancel()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.interval)
                if Task.isCancelled { return }
                self?.beatNow()
            }
        }
        log.info("Hub heartbeat started")
    }

    /// Stop heartbeats and write a final "going offline gracefully"
    /// record so receivers don't alarm.
    public func stop() {
        timer?.cancel()
        timer = nil
        let status = makeStatus(publisherEnabled: false)
        Task { await publisher.write(status) }
        log.info("Hub heartbeat stopped (wrote graceful-off)")
    }

    /// Write a heartbeat now. Also called from app-active transitions so
    /// a Hub that just woke refreshes its timestamp promptly.
    public func beatNow() {
        let status = makeStatus(publisherEnabled: MotionEventRelaySettings.publisherEnabled)
        Task { await Self.beat(write: { await publisher.write(status) }, cameras: cameras) }
    }

    /// One heartbeat, and then the cleanup of old alerts. That needs iCloud's own
    /// date, so without one, because the heartbeat wasn't saved, nothing is deleted.
    static func beat(
        write: () async -> Date?,
        cameras: () -> Set<UUID>,
        clean: (Set<UUID>, _ serverTime: Date) async -> Void = { await AlertCleanup.runIfDue(cameras: $0, serverTime: $1) }
    ) async {
        guard let serverTime = await write() else { return }
        await clean(cameras(), serverTime)
    }

    private func makeStatus(publisherEnabled: Bool) -> HubStatus {
        HubStatus(
            hubDeviceID: HubDeviceIdentity.current(),
            hubDeviceName: Host.current().localizedName ?? "Mac",
            lastSeen: Date(),
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            relayPublisherEnabled: publisherEnabled,
            canDescribe: OnDeviceModel.availability == .available
        )
    }
}
#endif
