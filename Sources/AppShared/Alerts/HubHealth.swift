import Foundation
import Observation
import OSLog

/// 0.7.0 — observable model behind the "Hub offline" banner. Reads the
/// `HubStatus` heartbeats every device's Hub publishes to the shared
/// private CloudKit database and decides whether to surface "Hub offline
/// — notifications paused".
///
/// The staleness decision is intentionally a *local* judgment, not a
/// push: a Hub that goes silent sends nothing, so "offline" can only be
/// inferred by comparing the heartbeat's age against a threshold. The
/// decision logic is a pure `nonisolated static func` so it unit-tests
/// without CloudKit, an actor hop, or a clock (mirrors
/// `CameraNotificationHealth`'s testable evaluator).
@MainActor
@Observable
public final class HubHealth {
    public static let shared = HubHealth()

    public private(set) var state: HubAvailability = .unknown

    /// The heartbeats from the last `refresh()`.
    var statuses: [HubStatus] = []

    /// The Mac that writes the AI descriptions, so this device doesn't have
    /// to. Nil also when that isn't known, or no longer: a device can stay
    /// open for days without a `refresh()`.
    public var describingMac: String? { describingMac(at: Date()) }

    /// 3× the 5-minute heartbeat cadence — absorbs a missed beat or
    /// CloudKit propagation lag without a false alarm.
    public static let stalenessThreshold: TimeInterval = 15 * 60

    @ObservationIgnored private let reader: CloudKitHubStatusReader
    @ObservationIgnored private let log = Logger(subsystem: "com.reolens.Reolens", category: "HubHealth")

    public init(reader: CloudKitHubStatusReader = CloudKitHubStatusReader()) {
        self.reader = reader
    }

    /// Fetch the latest heartbeats and recompute `state`. Call on
    /// foreground transitions (and optionally a short visible-screen
    /// timer). Cheap and deterministic — no push budget.
    public func refresh(now: Date = Date()) async {
        guard let fetched = await reader.fetchAll() else {
            statuses = []
            state = .unknown
            return
        }
        statuses = fetched
        state = Self.evaluate(statuses: statuses, now: now, threshold: Self.stalenessThreshold)
    }

    func describingMac(at now: Date) -> String? {
        Self.describingMac(statuses: statuses, now: now, threshold: Self.stalenessThreshold)
    }

    /// The most recently seen Mac that sends alerts and can describe them.
    nonisolated static func describingMac(statuses: [HubStatus], now: Date, threshold: TimeInterval) -> String? {
        statuses.filter { $0.relayPublisherEnabled && $0.canDescribe && $0.age(at: now) <= threshold }
            .min { $0.age(at: now) < $1.age(at: now) }?.hubDeviceName
    }

    /// Pure staleness decision. Uses each record's CloudKit server
    /// `modificationDate` (skew-proof), falling back to the client
    /// `lastSeen` only when the server stamp is absent. A future-dated
    /// stamp (skew the other way) yields a non-positive age, which counts
    /// as fresh.
    public nonisolated static func evaluate(
        statuses: [HubStatus],
        now: Date,
        threshold: TimeInterval
    ) -> HubAvailability {
        func latest(_ statuses: [HubStatus]) -> HubStatus? {
            statuses.min { $0.age(at: now) < $1.age(at: now) }
        }
        guard let lastSeen = latest(statuses) else { return .noHubEverConfigured }

        // Only Macs that send alerts can be online or offline. One that was
        // just turned off still has a fresh heartbeat.
        guard let mostRecent = latest(statuses.filter(\.relayPublisherEnabled)) else {
            return .roleOff(name: lastSeen.hubDeviceName)
        }

        // A single live one is enough.
        if mostRecent.age(at: now) <= threshold {
            return .online(name: mostRecent.hubDeviceName)
        }

        return .offline(
            name: mostRecent.hubDeviceName,
            lastSeen: mostRecent.serverModifiedAt ?? mostRecent.lastSeen
        )
    }
}

/// Resolved hub availability for the UI.
public enum HubAvailability: Equatable, Sendable {
    /// CloudKit unreachable, or not yet fetched.
    case unknown
    /// Zero `HubStatus` records — the user never set up a Hub. Show
    /// nothing; don't nag.
    case noHubEverConfigured
    /// At least one Hub's heartbeat is fresh.
    case online(name: String)
    /// Every known Hub gracefully turned its publisher off — neutral.
    case roleOff(name: String)
    /// A Hub that was publishing has gone stale — a real outage.
    case offline(name: String, lastSeen: Date)

    /// Whether the alarming "Hub offline — notifications paused" banner
    /// should be shown. Only the genuine-outage case qualifies.
    public var showsOfflineBanner: Bool {
        if case .offline = self { return true }
        return false
    }
}
