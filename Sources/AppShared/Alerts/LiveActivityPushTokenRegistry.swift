import Foundation
import OSLog

private let log = Logger(subsystem: "com.reolens.app", category: "live-activity-push")

/// 0.5.1 — Persists the push tokens iOS hands us for in-flight Live
/// Activities, indexed by activity ID and camera UUID.
///
/// **0.7.0 correction:** these tokens are a **device-local index**, NOT
/// fuel for a server. Reolens has no APNs provider and never will (a
/// true ActivityKit push requires a `.p8`-signed provider server, which
/// AGENTS.md §5 forbids). The "Live Activity relay" shipped in 0.7.0 is
/// the *receiver* updating its own activity locally when the Hub's
/// relayed `MotionEvent` arrives — see `LiveActivityRelayUpdater`. The
/// persisted `pushTokenHex` is retained only for diagnostics and is
/// never transmitted off-device. Do not "finish" this by standing up a
/// push server.
///
/// Schema is intentionally minimal: per-activity ID we store the
/// raw APNs token (hex string) + the camera UUID it belongs to +
/// the iOS-issued token freshness timestamp.
///
/// Storage: iCloud Drive ubiquity container next to bookmarks. Local
/// fallback under Documents matches the bookmark store pattern.
public actor LiveActivityPushTokenRegistry {
    public static let shared = LiveActivityPushTokenRegistry()

    public struct Token: Codable, Sendable, Hashable {
        public let activityID: String
        public let cameraID: UUID
        public let pushTokenHex: String
        public let issuedAt: Date

        public init(activityID: String, cameraID: UUID, pushTokenHex: String, issuedAt: Date) {
            self.activityID = activityID
            self.cameraID = cameraID
            self.pushTokenHex = pushTokenHex
            self.issuedAt = issuedAt
        }
    }

    private static let fileName = "live-activity-tokens_v1.json"

    private var tokens: [String: Token] = [:]
    private var didLoad = false
    private let folder: URL?

    /// Without a `folder`, iCloud Drive or Documents, looked up on first use.
    public init(folder: URL? = nil) {
        self.folder = folder
    }

    public func register(_ token: Token) async {
        await ensureLoaded()
        tokens[token.activityID] = token
        persist()
        log.info("Registered Live Activity push token activity=\(token.activityID, privacy: .public) camera=\(token.cameraID, privacy: .public)")
    }

    public func forget(activityID: String) async {
        await ensureLoaded()
        guard tokens.removeValue(forKey: activityID) != nil else { return }
        persist()
    }

    /// Tokens currently registered, keyed by activity ID. Exposed for
    /// the future server-driven sender to drain on demand.
    public func snapshot() async -> [Token] {
        await ensureLoaded()
        return Array(tokens.values)
    }

    // MARK: - Persistence

    private static var rootDirectory: URL? {
        FileManager.default.url(forUbiquityContainerIdentifier: "iCloud.com.reolens.Reolens")?
            .appending(path: "Documents/live-activity-tokens")
    }

    private static var localFallback: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return docs.appending(path: "Reolens/live-activity-tokens")
    }

    private func storageURL() -> URL {
        let base = folder ?? Self.rootDirectory ?? Self.localFallback
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appending(path: Self.fileName)
    }

    private func ensureLoaded() async {
        guard !didLoad else { return }
        didLoad = true
        let url = storageURL()
        guard let data = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([String: Token].self, from: data) {
            self.tokens = decoded
        }
    }

    private func persist() {
        let url = storageURL()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(tokens) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
