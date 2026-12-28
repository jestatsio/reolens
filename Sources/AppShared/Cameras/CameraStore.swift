import Foundation
import Observation
import SwiftUI  // for move(fromOffsets:toOffset:)
import ReolinkAPI

/// Surfaced when a Keychain password write fails — usually a
/// keychain-access-group or iCloud entitlement mismatch from a
/// signing-identity change. Views
/// observe `CameraStore.passwordSaveError` and present an alert,
/// then clear the field by setting it back to nil.
public struct PasswordSaveError: Sendable, Equatable, Identifiable {
    public let deviceID: UUID
    public let message: String

    public var id: UUID { deviceID }

    public init(deviceID: UUID, message: String) {
        self.deviceID = deviceID
        self.message = message
    }
}

/// The recording an alert is about, from the tap until `RecordingsView` has it.
public struct PendingRecordingScroll: Sendable, Equatable {
    public let deviceID: UUID
    public let channel: Int
    public let at: Date

    public init(deviceID: UUID, channel: Int, at: Date) {
        self.deviceID = deviceID
        self.channel = channel
        self.at = at
    }

    /// Nil for every camera but the one the alert is about.
    public func time(deviceID: UUID, channel: Int) -> Date? {
        self.deviceID == deviceID && self.channel == channel ? at : nil
    }
}

extension CameraEntry {
    /// How far the user turned a camera's picture, in degrees clockwise. The open camera
    /// counts where an older version turned only one stream.
    func rotation(channel: Int) -> Int {
        let turns = Self.streams.map { channelStreamRotations["\(channel):\($0.rawValue)"] }
        if let open = turns[0] { return open }
        // This version turns all three. Without the first, an older one turned the open camera back.
        if let grid = turns[1], grid == turns[2] { return 0 }
        return turns[1] ?? turns[2] ?? 0
    }

    mutating func setRotation(_ degrees: Int, channel: Int) {
        let turn = Self.normalized(degrees)
        var all = channelStreamRotations
        for stream in Self.streams { all["\(channel):\(stream.rawValue)"] = turn == 0 ? nil : turn }
        // In one step, because each change turns the saved picture.
        channelStreamRotations = all
    }

    /// The rotation of every channel that has one.
    var turns: [Int: Int] {
        let channels = Set(channelStreamRotations.keys.compactMap { $0.split(separator: ":").first.flatMap { Int($0) } })
        return Dictionary(uniqueKeysWithValues: channels.map { ($0, rotation(channel: $0)) })
    }

    static func normalized(_ degrees: Int) -> Int { (degrees % 360 + 360) % 360 }

    /// The open camera's stream first.
    private static let streams: [StreamKind] = [.main, .sub, .ext]
}

/// Persisted camera definition (no password — that's in Keychain).
public struct CameraEntry: Identifiable, Hashable, Sendable, Codable {
    public let id: UUID
    public var displayName: String
    public var host: String
    public var port: Int
    public var username: String
    public var useHTTPS: Bool
    public var preferredCodec: VideoCodec
    /// How far the user turned each camera's picture, in degrees clockwise (90, 180, 270).
    /// `rotation(channel:)` reads it. The keys are `"{channel}:{stream}"`, e.g. `"0:main"`:
    /// up to 0.10 each stream had its own rotation, and those versions still read the list.
    /// The streams of a camera with two lenses can lie differently, but that is turned
    /// by itself (`uprightTurn`) and never saved here.
    public var channelStreamRotations: [String: Int] = [:]
    /// Channels that the user has manually marked dual-lens. Used when the
    /// hub's `GetChannelstatus` doesn't report a `typeInfo` we recognize
    /// (Home Hub Pro returns nil for many paired cameras, including Argus
    /// 4 Pro on current firmware).
    public var dualLensOverrides: Set<Int> = []
    /// Multi-camera grid layout preset (Adaptive / 1-up / 2×2 / 3×3 / ...).
    /// Defaults to `.adaptive`.
    public var gridPreset: GridPreset = .adaptive
    /// User-customized channel order for the grid. Channel IDs not in this
    /// list are appended in the device's natural order. Empty means
    /// "show in natural order" — same effect as nothing-customized.
    public var channelOrder: [Int] = []
    /// Base64-encoded SHA-256 of the leaf certificate's DER, recorded
    /// on the first successful HTTPS handshake. Subsequent connections
    /// verify against this and refuse on mismatch. nil means "not yet
    /// recorded" (TOFU first-use). Added in 0.4.1. Forward-compatible
    /// per AGENTS.md §7 — older apps decode-and-ignore this field;
    /// newer apps tolerate it being absent.
    public var tlsFingerprint: String? = nil
    /// Channels where the user has hidden Reolens' in-tile app badges
    /// (camera name, motion / AI icons) so the camera's own OSD
    /// overlay isn't fought over. Per-channel because some channels
    /// on a Hub may have OSD off (top-left clear) while others have
    /// it on. Added in 0.4.1; forward-compatible decode-and-ignore.
    public var hiddenAppBadgeChannels: Set<Int> = []

    /// Unused since 0.11. Kept because devices on 0.10 share this file.
    public var homeKitEnabled: Bool = false

    /// Reolink camera UID, captured on a successful Baichuan login.
    /// Nothing uses it since 0.11; it stays so the synced
    /// `cameras.json` keeps its shape. Never shown to the user.
    public var uid: String? = nil

    /// 0.9.0 A4 — control plane the session should use to reach this camera.
    /// `nil` means "auto / unknown": the first connect probes HTTP:80 →
    /// HTTPS:443 → Baichuan:9000 and persists the result here. A persisted
    /// `.baichuan` is written after a successful Baichuan fallback so the next
    /// connect skips the 80/443 attempts a web-API-off camera will only refuse
    /// (GitHub #76). Forward-compatible decode-and-ignore for older builds; an
    /// unrecognized future value decodes to `nil`.
    public var controlTransport: ControlTransport? = nil

    public init(
        id: UUID = UUID(),
        displayName: String,
        host: String,
        port: Int = 80,
        username: String,
        useHTTPS: Bool = false,
        preferredCodec: VideoCodec = .h264,
        channelStreamRotations: [String: Int] = [:],
        dualLensOverrides: Set<Int> = [],
        gridPreset: GridPreset = .adaptive,
        channelOrder: [Int] = [],
        tlsFingerprint: String? = nil,
        hiddenAppBadgeChannels: Set<Int> = [],
        homeKitEnabled: Bool = false,
        uid: String? = nil,
        controlTransport: ControlTransport? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.host = host
        self.port = port
        self.username = username
        self.useHTTPS = useHTTPS
        self.preferredCodec = preferredCodec
        self.channelStreamRotations = channelStreamRotations
        self.dualLensOverrides = dualLensOverrides
        self.gridPreset = gridPreset
        self.channelOrder = channelOrder
        self.tlsFingerprint = tlsFingerprint
        self.hiddenAppBadgeChannels = hiddenAppBadgeChannels
        self.homeKitEnabled = homeKitEnabled
        self.uid = uid
        self.controlTransport = controlTransport
    }

    /// Codable conformance: serialize the dict with String keys so JSON is round-trip clean.
    package enum CodingKeys: String, CodingKey {
        case id, displayName, host, port, username, useHTTPS, preferredCodec,
             channelRotations,         // legacy: per-channel rotation, no stream split
             channelStreamRotations,   // new: per-(channel, stream) rotation
             dualLensOverrides,
             gridPreset,
             channelOrder,
             tlsFingerprint,           // 0.4.1: TOFU TLS pinning
             hiddenAppBadgeChannels,   // 0.4.1: per-channel "hide app badges"
             homeKitEnabled,           // unused since 0.11, kept for 0.10 devices
             uid,                      // 0.7.0 Phase 4b: Reolink camera UID
             controlTransport          // 0.9.0 A4: persisted control plane (skip web-API re-probe)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.displayName = try c.decode(String.self, forKey: .displayName)
        self.host = try c.decode(String.self, forKey: .host)
        self.port = try c.decode(Int.self, forKey: .port)
        self.username = try c.decode(String.self, forKey: .username)
        self.useHTTPS = try c.decode(Bool.self, forKey: .useHTTPS)
        self.preferredCodec = try c.decode(VideoCodec.self, forKey: .preferredCodec)
        // New per-stream rotation map. Falls back to migrating the legacy
        // `channelRotations` (one rotation per channel, shared by all
        // streams) into both `:main` and `:sub` entries — preserves the
        // user's previous configuration on first launch of this build.
        if let newDict = try? c.decode([String: Int].self, forKey: .channelStreamRotations), !newDict.isEmpty {
            self.channelStreamRotations = newDict
        } else if let legacy = try? c.decode([String: Int].self, forKey: .channelRotations) {
            var migrated: [String: Int] = [:]
            for (k, v) in legacy {
                guard Int(k) != nil else { continue }
                migrated["\(k):main"] = v
                migrated["\(k):sub"] = v
            }
            self.channelStreamRotations = migrated
        } else {
            self.channelStreamRotations = [:]
        }
        // Backward-compat: the field is optional so existing cameras.json
        // files without it continue to deserialize cleanly.
        let overrideList = (try? c.decode([Int].self, forKey: .dualLensOverrides)) ?? []
        self.dualLensOverrides = Set(overrideList)
        // Grid layout state — also optional for older files.
        self.gridPreset = (try? c.decode(GridPreset.self, forKey: .gridPreset)) ?? .adaptive
        self.channelOrder = (try? c.decode([Int].self, forKey: .channelOrder)) ?? []
        // 0.4.1 fields: optional + default-empty, so older
        // cameras.json files (or future schema revisions that drop
        // them) deserialize cleanly per AGENTS.md §7.
        self.tlsFingerprint = try? c.decodeIfPresent(String.self, forKey: .tlsFingerprint)
        let hiddenBadgesList = (try? c.decode([Int].self, forKey: .hiddenAppBadgeChannels)) ?? []
        self.hiddenAppBadgeChannels = Set(hiddenBadgesList)
        // 0.6.0 Slice B2 — optional + default-OFF so older
        // cameras.json without the field decodes cleanly. Per
        // AGENTS.md §7's forward-compatible-decode rule.
        self.homeKitEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .homeKitEnabled)) ?? false
        // Optional: files from before 0.7.0 don't have it.
        self.uid = try? c.decodeIfPresent(String.self, forKey: .uid)
        // 0.9.0 A4 — optional + `try?` so an absent key (legacy cameras.json)
        // OR an unrecognized future transport string both decode to nil rather
        // than throwing. AGENTS.md §7 forward-compatible-decode.
        self.controlTransport = try? c.decodeIfPresent(ControlTransport.self, forKey: .controlTransport)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(displayName, forKey: .displayName)
        try c.encode(host, forKey: .host)
        try c.encode(port, forKey: .port)
        try c.encode(username, forKey: .username)
        try c.encode(useHTTPS, forKey: .useHTTPS)
        try c.encode(preferredCodec, forKey: .preferredCodec)
        try c.encode(channelStreamRotations, forKey: .channelStreamRotations)
        try c.encode(Array(dualLensOverrides).sorted(), forKey: .dualLensOverrides)
        try c.encode(gridPreset, forKey: .gridPreset)
        try c.encode(channelOrder, forKey: .channelOrder)
        try c.encodeIfPresent(tlsFingerprint, forKey: .tlsFingerprint)
        // Encode hidden-badge channels even when empty, so a user's
        // explicit "all visible" stays distinguishable from "never
        // configured" in downstream tooling.
        try c.encode(Array(hiddenAppBadgeChannels).sorted(), forKey: .hiddenAppBadgeChannels)
        // 0.6.0 Slice B2 — only emit when ON so the JSON payload
        // doesn't gain a noisy `homeKitEnabled: false` field on
        // every camera. Older Reolens builds reading a newer file
        // tolerate the field's absence by defaulting to false.
        if homeKitEnabled {
            try c.encode(true, forKey: .homeKitEnabled)
        }
        // 0.7.0 Phase 4b — emit only when a UID has actually
        // been captured. A camera that's never reached a
        // successful LAN login stays "uid-less" and the JSON
        // doesn't gain a noisy `uid: null` line.
        try c.encodeIfPresent(uid, forKey: .uid)
        // 0.9.0 A4 — emit only when actually known so an un-probed camera
        // doesn't gain a `controlTransport: null` line and iCloud-sync diffs
        // stay clean vs. a pre-0.9.0 cameras.json.
        try c.encodeIfPresent(controlTransport, forKey: .controlTransport)
    }
}

@MainActor
@Observable
public final class CameraStore {
    public var cameras: [CameraEntry] = [] {
        didSet { turnSavedPictures(from: oldValue) }
    }
    /// The open camera. The last one opens again at the next launch.
    public var selection: SidebarSelection? {
        didSet {
            if let id = selection?.deviceID { preferences.lastViewedCameraID = id }
            // Kept, an alert's clip would play when the person comes back later.
            if let alert = pendingRecordingScroll,
               selection != .channel(deviceID: alert.deviceID, channel: alert.channel) {
                pendingRecordingScroll = nil
            }
        }
    }
    public var section: AppSection = .live
    private let listPersistence: CameraListPersistence
    public var sessions: [CameraEntry.ID: CameraSession] = [:]
    /// 0.5.1 — hub expand/collapse state lives in `HubExpansionStore`
    /// so it persists locally AND syncs across devices via
    /// `NSUbiquitousKeyValueStore`. The default is "everything
    /// expanded" (empty `collapsedHubs` set) so newly-paired hubs
    /// surface their channels without an extra click.
    public var hubExpansion: HubExpansionStore { places.hubExpansion }
    /// Per-device preferred order for the top-level camera list.
    /// **Not synced via iCloud** — different platforms (sidebar / tab /
    /// single column) have different optimal orderings, and avoiding a
    /// `cameras.json` schema bump keeps older Reolens versions on the
    /// user's other Apple devices compatible. See AGENTS.md "backward-
    /// compatible sync schema". Empty array means "use natural insertion
    /// order"; reconciled with the current `cameras` list at read time
    /// so newly-synced devices appear at the end automatically.
    public var cameraOrder: [UUID] = [] {
        didSet { persistCameraOrder() }
    }
    /// 0.6.0 Slice 15 — UserDefaults-backed prefs extracted into
    /// `AppPreferences`. Held privately and proxied via the existing
    /// `developerMode` / `showCameraNameOnFeed` properties below so
    /// the public surface is unchanged. Marked `@ObservationIgnored`
    /// because the embedded type is itself `@Observable` and surfaces
    /// its own change tracking — we don't want double-notification.
    @ObservationIgnored
    public let preferences: AppPreferences

    /// 0.6.0 Slice 15b — Keychain-side carve-out. Owns password
    /// reads/writes/deletes and the iCloud Keychain sync toggle.
    /// Surfaced publicly so the new `EnterPasswordSheet` / iCloud
    /// sync section can call it directly when convenient, but
    /// CameraStore still exposes the legacy proxy methods below
    /// (`setPassword`, `passwordSaveError`, `iCloudKeychainSync
    /// Enabled`, `migrateKeychainSync`) so existing consumers don't
    /// have to change.
    public var keychainStore: CameraKeychainStore { places.keychain }

    /// Where this home keeps what its screens show.
    @ObservationIgnored
    public let places: HomePlaces

    /// Developer mode. Surfaces diagnostic UI (Raw JSON popovers,
    /// verbose log buttons, etc.). Now backed by `AppPreferences`;
    /// keeps the existing CameraStore API so consumers don't change.
    public var developerMode: Bool {
        get { preferences.developerMode }
        set { preferences.developerMode = newValue }
    }

    /// Non-isolated peek at the developer-mode flag for code that
    /// runs outside the MainActor (logging hooks in `CameraSession`
    /// task continuations, background relay observers, etc.). Reads
    /// directly from `UserDefaults` so it doesn't need to hop the
    /// actor just to decide whether to emit a `.debug` log line.
    public static var developerModeIsOn: Bool {
        AppPreferences.developerModeIsOn
    }
    private static let cameraOrderKey = "com.reolens.cameraOrder"

    /// 0.5.1 — global "Show camera name on feed" preference. Default OFF
    /// because Reolink cameras typically burn their own OSD (date / time
    /// / name) into the top-left of the frame, so our app badge collides
    /// with it and the user has to chase the timestamp around. Users who
    /// want our label back can flip this on in Settings > Viewing.
    /// Per-channel `hiddenAppBadgeChannels` still acts as an override:
    /// when the global is ON, individual channels can still be hidden.
    public var showCameraNameOnFeed: Bool {
        get { preferences.showCameraNameOnFeed }
        set { preferences.showCameraNameOnFeed = newValue }
    }

    /// The sidebar's highlighted row. Live without an open camera is all cameras.
    /// Choosing another section keeps the open camera.
    public var sidebarItem: SidebarItem? {
        get { section == .live ? selection.map(SidebarItem.camera) ?? .section(.live) : .section(section) }
        set {
            switch newValue {
            case .section(let new):
                section = new
                if new == .live { selection = nil }
            case .camera(let new):
                section = .live
                selection = new
            case nil:
                if section == .live { selection = nil }
            }
        }
    }

    /// The iPhone Live tab's path: the open camera, or empty for all cameras.
    public var livePath: [SidebarItem] {
        get { selection.map { [.camera($0)] } ?? [] }
        set {
            if case .camera(let last) = newValue.last {
                selection = last
            } else {
                selection = nil
            }
        }
    }

    // MARK: - State of the saved list

    /// There is a saved list, but it can't be read right now.
    public private(set) var listIsUnreadable = false
    /// Whether iCloud has answered, so that no camera is missing in the list.
    var listIsComplete: Bool { !listIsUnreadable && listPersistence.lastReadWasComplete }
    /// Whether any camera has a password on this device. Nil when that can't be
    /// told, because the list or the Keychain can't be read.
    var hasAnyPassword: Bool? {
        listIsUnreadable ? nil : keychainStore.hasAnyPassword(for: cameras.map(\.id))
    }
    /// No cameras to show, only because the list can't be read.
    public var camerasAreMissing: Bool { listIsUnreadable && cameras.isEmpty }
    /// The cameras that are in the list, for what deletes the old leftovers of all others.
    /// Nil until a list was read or saved here: a new device, a reinstalled app or a
    /// slow iCloud shows no cameras either, and nobody has removed any.
    public var knownCameraIDs: Set<UUID>? {
        hasSeenList && !camerasAreMissing ? Set(cameras.map(\.id)) : nil
    }
    /// `saved` can't tell: it is also empty when there is no list.
    private var hasSeenList = false
    /// Drives the alert for a change that couldn't be saved and was undone.
    public var listSaveFailed = false
    /// The list as it was last read or saved, nil until it could be read. A save
    /// compares with it to tell what changed here from what another device changed.
    private var saved: [CameraEntry]?
    private var hasNoList: Bool { saved?.isEmpty ?? true }
    /// `cameras` without a change that isn't saved yet: what a failed one goes back to.
    private var committed: [CameraEntry] = []
    /// This device found no list and started one, so one that shows up later
    /// must not cost the cameras added here. Kept across launches, until a list
    /// joined ours or came back with a change from another device while the app runs.
    private var startedList: Bool {
        get { preferences.defaults.bool(forKey: Self.startedListKey) }
        set { preferences.defaults.set(newValue, forKey: Self.startedListKey) }
    }
    static let startedListKey = "com.reolens.startedCameraList"

    /// Tests replace it: the shared service creates a folder in the user's caches,
    /// and the widgets' pictures are in the real App Group.
    @ObservationIgnored package var purgePreviews: @Sendable (UUID) async -> Void = {
        await CameraPreviewService.shared.purge(cameraID: $0)
        await CameraPreviewService.forgetCameras()
        await ClipPictures.shared.purge(camera: $0)
    }
    /// Turns a camera's saved pictures: its rotations by channel, and those before the change
    /// if they are known. Does nothing for a store over another list than the app's own.
    @ObservationIgnored package var turnPictures: @Sendable (UUID, [Int: Int], [Int: Int]?) async -> Void = { _, _, _ in }
    @ObservationIgnored private(set) var lastTurn: Task<Void, Never>?
    /// Removes the saved live and clip pictures of cameras that aren't in the list.
    private let purgePictures: @Sendable (Set<UUID>) async -> Void
    /// The user's own cameras, which Apple TV and the Watch show too. Not the demo's
    /// and not those of a test.
    private let isUsersHome: Bool
    /// The cameras whose pictures were last kept.
    @ObservationIgnored private var picturesKeptFor: Set<UUID>?
    /// The last removal, so that tests can wait for it.
    @ObservationIgnored package private(set) var pictureCleanup: Task<Void, Never>?

    public init(
        listPersistence: CameraListPersistence = .shared,
        preferences: AppPreferences = AppPreferences(),
        places: HomePlaces = .user,
        keychainStore: CameraKeychainStore? = nil,
        purgePictures: (@Sendable (Set<UUID>) async -> Void)? = nil
    ) {
        // The saved pictures go with the app's own list. A store over another
        // list, as in tests, must leave them alone.
        if let purgePictures {
            self.purgePictures = purgePictures
        } else if listPersistence === CameraListPersistence.shared {
            self.purgePictures = {
                await CameraPreviewService.shared.purge(keeping: $0)
                await ClipPictures.shared.purge(keeping: $0)
            }
        } else {
            self.purgePictures = { _ in }
        }
        if listPersistence === CameraListPersistence.shared {
            turnPictures = { await CameraPreviewService.shared.follow(cameraID: $0, turns: $1, from: $2) }
        }
        self.listPersistence = listPersistence
        isUsersHome = places.sample == nil && listPersistence === CameraListPersistence.shared
        self.preferences = preferences
        var places = places
        if let keychainStore { places.keychain = keychainStore }
        self.places = places
        // Restore the device-local sidebar order (UUID strings). Filter to
        // valid UUIDs defensively in case anything was corrupted.
        if let raw = preferences.defaults.array(forKey: Self.cameraOrderKey) as? [String] {
            self.cameraOrder = raw.compactMap(UUID.init(uuidString:))
        }
        load()
        // Watch for remote pushes from a sibling device. When another
        // Mac/iPad/iPhone signs in to the same iCloud account writes
        // `cameras.json`, this fires and we rebuild the in-memory model.
        listPersistence.observeRemoteChanges { [weak self] in
            self?.reloadFromStorageIfChanged()
        }
    }

    /// The user's camera list ordered for display in any tile/row UI.
    /// New cameras (not yet in `cameraOrder`) appear at the end so they
    /// don't get hidden after a fresh iCloud sync.
    public func orderedCameras() -> [CameraEntry] {
        let natural = cameras.map(\.id)
        let reconciled = ReorderList.reconciled(order: cameraOrder, natural: natural)
        let byID = Dictionary(uniqueKeysWithValues: cameras.map { ($0.id, $0) })
        return reconciled.compactMap { byID[$0] }
    }

    /// Filter the ordered camera list by a free-text search query. Empty
    /// query returns the full ordered list (same as `orderedCameras()`).
    /// Matches the device's name or address, or the name of one of a hub's
    /// cameras, ignoring case and accents.
    public func orderedCameras(matching query: String) -> [CameraEntry] {
        let ordered = orderedCameras()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ordered }
        return ordered.filter { entry in
            entry.displayName.matches(search: trimmed) || entry.host.matches(search: trimmed)
                || (sessions[entry.id]?.liveChannels ?? []).contains { $0.title.matches(search: trimmed) }
        }
    }

    /// The cameras to show under a hub found by `orderedCameras(matching:)`.
    /// All of them when only the hub itself matches.
    public func channels(of deviceID: UUID, matching query: String) -> [ChannelStatus] {
        let all = sessions[deviceID]?.liveChannels ?? []
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let found = all.filter { $0.title.matches(search: trimmed) }
        return found.isEmpty ? all : found
    }

    /// Every camera in the order of the sidebar, those on a hub one by one.
    public var allCameras: [SidebarSelection] {
        orderedCameras().flatMap { entry -> [SidebarSelection] in
            guard let session = sessions[entry.id], !session.shownChannels.isEmpty else { return [.device(entry.id)] }
            return session.shownChannels.map { session.selection(of: $0.channel) }
        }
    }

    /// `List.onMove`: offsets are into `group`, or else into `orderedCameras()`.
    /// Cameras that aren't in the group keep their places.
    public func moveCameras(_ group: [CameraEntry.ID]? = nil, fromOffsets source: IndexSet, toOffset target: Int) {
        let order = orderedCameras().map(\.id)
        // A camera can have been removed since the list was drawn.
        var moved = group ?? order
        guard Set(moved).isSubset(of: order),
              source.allSatisfy(moved.indices.contains), (0...moved.count).contains(target) else { return }
        moved.move(fromOffsets: source, toOffset: target)
        let members = Set(moved)
        var next = moved.makeIterator()
        cameraOrder = order.map { members.contains($0) ? next.next() ?? $0 : $0 }
    }

    /// One camera up (-1) or down (1) in `group`, or else in the whole list. Does
    /// nothing at its end.
    public func move(_ id: CameraEntry.ID, by step: Int, among group: [CameraEntry.ID]? = nil) {
        let group = group ?? orderedCameras().map(\.id)
        guard let old = group.firstIndex(of: id), group.indices.contains(old + step) else { return }
        moveCameras(group, fromOffsets: [old], toOffset: step > 0 ? old + step + 1 : old + step)
    }

    private func persistCameraOrder() {
        let strings = cameraOrder.map { $0.uuidString }
        preferences.defaults.set(strings, forKey: Self.cameraOrderKey)
    }

    /// "Open the recordings tab and scroll-to-and-play this clip"
    /// hint, set by `applyPendingIntentFocus` whenever a recording-
    /// aged notification tap routes in. RecordingsView consumes
    /// (and clears) it on appear. Added in 0.4.1 to deliver
    /// notification-tap → exact-clip routing.
    public var pendingRecordingScroll: PendingRecordingScroll?

    /// Goes up with each request for live video. A second one for the camera on
    /// screen changes nothing else, and still has to show its live video.
    public private(set) var liveAlertCount = 0

    /// Apply any pending focus request written by `OpenCameraIntent`
    /// (Shortcuts / Siri) or by a notification tap. Called by each
    /// app's scene on launch and on foreground. Idempotent — consumes
    /// the pending key so it doesn't re-apply across background/
    /// foreground cycles.
    ///
    /// Returns whether it opened something: false without a request, or for a
    /// camera that isn't in the list.
    @discardableResult
    public func applyPendingIntentFocus() -> Bool {
        guard let target = AppIntentFocus.consumePending() else { return false }
        switch target {
        case .liveCamera(let id), .liveChannel(let id, _), .recording(let id, _, _):
            // A widget, an alert or a shortcut can name a camera that is gone.
            guard cameras.contains(where: { $0.id == id }) else { return false }
            section = .live
        case .digest:
            break  // a sheet, so it opens over the current section
        }
        switch target {
        case .liveCamera(let id):
            selection = .device(id)
            liveAlertCount += 1
        case .liveChannel(let id, let channelID):
            // Hub-nested notification tap: surface the specific channel
            // rather than the device-level grid.
            selection = .channel(deviceID: id, channel: channelID)
            liveAlertCount += 1
        case .recording(let id, let channelID, let at):
            // Surface the user straight into the channel's Recordings
            // tab + auto-play the closest clip. `pendingRecordingScroll`
            // is consumed by `RecordingsView` on appear; `selection`
            // points to the specific channel.
            selection = .channel(deviceID: id, channel: channelID)
            pendingRecordingScroll = PendingRecordingScroll(
                deviceID: id,
                channel: channelID,
                at: at
            )
        case .digest(let day):
            // 0.5.0 Theme A5 — open the digest detail sheet. The
            // active scene observes `pendingDigestDay` and presents
            // `DigestDetailView` as a sheet.
            pendingDigestDay = day
        }
        return true
    }

    /// 0.5.0 Theme A5 — set by `applyPendingIntentFocus` when the
    /// user taps the overnight digest notification. The hosting
    /// scene's `.sheet(item:)` reads (and clears) this to present
    /// `DigestDetailView`.
    public var pendingDigestDay: Date?

    /// Read-and-clear accessor for `pendingRecordingScroll`. Used by
    /// `RecordingsView` on appear so the scroll target only triggers
    /// once per notification tap.
    public func consumePendingRecordingScroll(deviceID: UUID, channel: Int) -> Date? {
        guard let time = pendingRecordingScroll?.time(deviceID: deviceID, channel: channel) else { return nil }
        pendingRecordingScroll = nil
        return time
    }

    /// False when the list couldn't be saved; then nothing was added, and the caller says so.
    public func add(_ entry: CameraEntry, password: String) -> Bool {
        cameras.append(entry)
        guard (try? write()) != nil else {
            cameras = committed
            return false
        }
        // Another device can have added the same camera a moment ago. Then theirs is in the list.
        let isOurs = cameras.contains { $0.id == entry.id }
        let id = isOurs ? entry.id : cameras.first { $0.isAt(entry) }?.id ?? entry.id
        if let withoutPassword = sessions.removeValue(forKey: id) {
            Task { await withoutPassword.disconnect() }
        }
        keychainStore.set(password: password, for: id)
        section = .live
        selection = .device(id)
        return true
    }

    /// Rename a camera or hub. An empty name is ignored. Cameras inside a
    /// hub keep the names the hub gives them.
    public func rename(_ id: CameraEntry.ID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = cameras.firstIndex(where: { $0.id == id }) else { return }
        cameras[i].displayName = trimmed
        save()
    }

    /// For a camera that got a new address from the router. It keeps its ID, and so its
    /// password, name and settings. A certificate it had has to be the same as before,
    /// so over HTTPS another device at the new address isn't trusted without asking.
    @discardableResult
    public func changeAddress(of id: CameraEntry.ID, to new: CameraEntry) -> Bool {
        guard let i = cameras.firstIndex(where: { $0.id == id }) else { return false }
        cameras[i].move(to: new)
        return save()
    }

    public func remove(_ id: CameraEntry.ID) {
        cameras.removeAll { $0.id == id }
        guard save() else { return }
        // Here too, because a list that isn't complete doesn't say it in `show`.
        if isUsersHome { Task { await TVCredentialSync.remove([id], from: self) } }
        if let session = sessions.removeValue(forKey: id) {
            Task { await session.disconnect() }
        }
        keychainStore.deletePassword(for: id)
        if selection?.deviceID == id { selection = nil }
        // 0.5.1 — prune the cross-device collapse state for the
        // removed hub so the iCloud KV index stays bounded.
        hubExpansion.forget(deviceID: id)
        // The demo has no saved pictures and no muted cameras of its own.
        guard places.sample == nil else { return }
        SharedContainer.cameraWasRemoved(id)
        Task { [purgePreviews] in await purgePreviews(id) }
        // 0.5.1 — prune the per-camera notification mute set so a
        // re-added camera with the same UUID doesn't inherit a
        // stranger's mute state.
        CameraNotificationPreferences.shared.forget(deviceID: id)
    }

    /// Store a new password for an existing device in the Keychain and
    /// rebuild the in-memory session against the new credentials.
    ///
    /// Used by the "Enter Password" flow when a device has synced in from
    /// another platform without credentials, or when the user has rotated
    /// the camera's password on the router/camera side. Does **not** touch
    /// `cameras.json` (the synced metadata). The password reaches iCloud
    /// Keychain only if the user turned sharing on.
    @discardableResult
    public func setPassword(_ password: String, for id: CameraEntry.ID) -> Bool {
        guard cameras.contains(where: { $0.id == id }) else { return false }
        guard keychainStore.set(password: password, for: id) else {
            // Failure populated `keychainStore.passwordSaveError` —
            // proxied through `passwordSaveError` below so UI alerts
            // observe identically to pre-Slice-15b.
            return false
        }
        rebuildSession(for: id)
        if isUsersHome { TVCredentialSync.camerasChanged(store: self) }
        return true
    }

    /// Replace a camera's session after its password changed, because
    /// sessions hold the password they were created with.
    ///
    /// Eagerly creates the new session and stores it in `sessions[id]`
    /// before returning. This is what makes the calling view re-render:
    /// `Keychain.set` is not @Observable, so a fresh-synced device that
    /// had no prior session would NOT trigger a re-render and the user
    /// would stay on the "No password" placeholder until a manual
    /// navigate-away-and-back. Writing to the observable `sessions`
    /// dictionary closes that gap.
    private func rebuildSession(for id: CameraEntry.ID) {
        // Tear down the existing session (if any) so a stale one with the
        // old password doesn't keep serving from cache.
        if let existing = sessions.removeValue(forKey: id) {
            Task { await existing.disconnect() }
        }
        // Force-rebuild via session(for:), which reads the new Keychain
        // value and writes the resulting CameraSession into `sessions`.
        // That write is observed by any view rendering this device.
        _ = session(for: id)
    }

    /// Latest password-save failure, surfaced from `setPassword(_:for:)`
    /// when Keychain refuses the write or the read-back fails. Views
    /// observe and present as an alert, then clear. Added in 0.4.1.
    /// 0.6.0 Slice 15b — backed by `CameraKeychainStore`. Setter
    /// retained so the existing "clear after presentation" pattern in
    /// the alert handlers (`store.passwordSaveError = nil`) still
    /// works.
    public var passwordSaveError: PasswordSaveError? {
        get { keychainStore.passwordSaveError }
        set { keychainStore.passwordSaveError = newValue }
    }

    /// Reset the session for a camera without touching its Keychain
    /// entry. Used by the "Reconnect" context-menu action when a
    /// session gets stuck — typically the hub's session token rotated
    /// or the LAN connection blipped, leaving the CGI client in an
    /// indefinitely-connecting state.
    ///
    /// Sequenced so the old session's CGI logout fully completes
    /// before the new session's login fires — Reolink hubs cap
    /// concurrent CGI sessions per credential, so an overlap between
    /// old-still-logging-out and new-trying-to-log-in made the hub
    /// reject the new login with "too many sessions." That was the
    /// "Reconnect doesn't work but delete-and-readd does" path on
    /// iCloud-synced hubs.
    public func reconnect(_ id: CameraEntry.ID) {
        guard cameras.contains(where: { $0.id == id }) else { return }
        if let existing = sessions.removeValue(forKey: id) {
            Task { @MainActor in
                await existing.disconnect()
                _ = self.session(for: id)
            }
        } else {
            _ = session(for: id)
        }
    }

    /// User's opt-in to iCloud Keychain password sync (AGENTS.md §4
    /// opt-in carve-out, added in 0.4.0). Default false. Bridged to
    /// `UserDefaults` so the same flag is visible to `Keychain`
    /// directly when it writes new items, and so the iOS app — which
    /// consumes `AppShared` as an SPM library and can't reach the
    /// `package`-scoped `Keychain` enum — can read the preference
    /// through this public surface. `migrateKeychainSync` sets it.
    public var iCloudKeychainSyncEnabled: Bool { keychainStore.iCloudSyncEnabled }

    /// Turn iCloud Keychain sync on or off: move every known camera
    /// password to the requested side, then set
    /// `iCloudKeychainSyncEnabled`. Turning sync on moves passwords to
    /// iCloud, keeping the newer of two different copies, and stays off if
    /// iCloud refuses any. Turning it off copies them here and keeps the
    /// iCloud copy. A camera whose password changed gets a new session.
    ///
    /// Returns counts of migrated, skipped (no password stored for that
    /// camera) and failed (write refused). Never throws; OSStatus errors
    /// are logged.
    @discardableResult
    public func migrateKeychainSync(toSync syncOn: Bool) -> (migrated: Int, skipped: Int, failed: Int) {
        // The switch would change without moving a single password.
        guard !camerasAreMissing else { return (0, 0, 0) }
        let ids = cameras.map(\.id)
        let before = ids.map { keychainStore.password(for: $0) }
        let result = keychainStore.migrate(accounts: ids, toSync: syncOn)
        for (id, old) in zip(ids, before) where keychainStore.password(for: id) != old {
            rebuildSession(for: id)
        }
        return (result.migrated, result.skipped, result.failed)
    }

    /// How far the user turned this camera's picture, in degrees clockwise.
    public func rotation(for deviceID: UUID, channel: Int) -> Int {
        cameras.first(where: { $0.id == deviceID })?.rotation(channel: channel) ?? 0
    }

    public func setRotation(_ degrees: Int, for deviceID: UUID, channel: Int) {
        guard let i = cameras.firstIndex(where: { $0.id == deviceID }) else { return }
        cameras[i].setRotation(degrees, channel: channel)
        save()
    }

    public func rotateClockwise(deviceID: UUID, channel: Int) {
        setRotation(rotation(for: deviceID, channel: channel) + 90, for: deviceID, channel: channel)
    }

    /// The saved pictures are turned as the video is, so they follow a change made here
    /// or on another device, also one from while the app was closed.
    private func turnSavedPictures(from old: [CameraEntry]) {
        // The demo has no saved pictures.
        guard places.sample == nil else { return }
        for camera in cameras {
            let before = old.first { $0.id == camera.id }
            guard before?.channelStreamRotations != camera.channelStreamRotations else { continue }
            // One after the other, or two quick turns could each start from the same picture.
            lastTurn = Task { [turnPictures, lastTurn] in
                await lastTurn?.value
                await turnPictures(camera.id, camera.turns, before?.turns)
            }
        }
    }

    /// Whether the camera-name badge over a live tile should be hidden.
    ///
    /// 0.5.1: the global default flipped to "hidden" because Reolink's
    /// own OSD already shows the camera name + timestamp in the same
    /// corner. The legacy per-channel `hiddenAppBadgeChannels` set still
    /// acts as an override: when the global is ON, channels listed in
    /// the set stay hidden. So the badge is shown only when the user
    /// has explicitly opted in globally AND not opted out on this
    /// channel.
    public func isAppBadgeHidden(deviceID: UUID, channel: Int) -> Bool {
        if !showCameraNameOnFeed { return true }
        return cameras.first(where: { $0.id == deviceID })?.hiddenAppBadgeChannels.contains(channel) ?? false
    }

    public func setAppBadgeHidden(_ hidden: Bool, deviceID: UUID, channel: Int) {
        guard let i = cameras.firstIndex(where: { $0.id == deviceID }) else { return }
        if hidden {
            cameras[i].hiddenAppBadgeChannels.insert(channel)
        } else {
            cameras[i].hiddenAppBadgeChannels.remove(channel)
        }
        save()
    }

    /// User-set dual-lens override for a given channel. Empty when the user
    /// hasn't explicitly flipped the toggle in channel settings.
    public func isDualLensOverride(deviceID: UUID, channel: Int) -> Bool {
        cameras.first(where: { $0.id == deviceID })?.dualLensOverrides.contains(channel) ?? false
    }

    public func setDualLensOverride(_ enabled: Bool, deviceID: UUID, channel: Int) {
        guard let i = cameras.firstIndex(where: { $0.id == deviceID }) else { return }
        if enabled {
            cameras[i].dualLensOverrides.insert(channel)
        } else {
            cameras[i].dualLensOverrides.remove(channel)
        }
        save()
    }

    /// The app saw two lenses in the picture. Like the other `record…` calls,
    /// it doesn't alarm anybody if that can't be saved.
    public func recordDualLens(deviceID: UUID, channel: Int) {
        guard let i = cameras.firstIndex(where: { $0.id == deviceID }) else { return }
        guard cameras[i].dualLensOverrides.insert(channel).inserted else { return }
        saveQuietly()
    }

    // MARK: - Grid layout

    public func gridPreset(for deviceID: UUID) -> GridPreset {
        cameras.first(where: { $0.id == deviceID })?.gridPreset ?? .adaptive
    }

    public func setGridPreset(_ preset: GridPreset, for deviceID: UUID) {
        guard let i = cameras.firstIndex(where: { $0.id == deviceID }) else { return }
        cameras[i].gridPreset = preset
        save()
    }

    /// Order the given channels according to the user's customized order.
    /// Channels missing from the stored order list are appended in their
    /// natural (camera-supplied) sequence.
    public func orderedChannels(for deviceID: UUID, channels: [ChannelStatus]) -> [ChannelStatus] {
        guard let stored = cameras.first(where: { $0.id == deviceID })?.channelOrder, !stored.isEmpty else {
            return channels
        }
        var remaining = channels
        var ordered: [ChannelStatus] = []
        for chID in stored {
            if let idx = remaining.firstIndex(where: { $0.channel == chID }) {
                ordered.append(remaining.remove(at: idx))
            }
        }
        ordered.append(contentsOf: remaining)
        return ordered
    }

    /// Move the channel ID `source` so it lands immediately before `target`
    /// in the persisted order. Channels not yet recorded in the order list
    /// are appended in their current natural sequence first, so the user's
    /// gesture moves the right tile from the right starting place.
    public func reorder(deviceID: UUID, source: Int, before target: Int, allChannels: [ChannelStatus]) {
        guard let i = cameras.firstIndex(where: { $0.id == deviceID }) else { return }
        var order = cameras[i].channelOrder
        // Seed from the natural order if we don't have one yet.
        if order.isEmpty {
            order = allChannels.map(\.channel)
        } else {
            for ch in allChannels where !order.contains(ch.channel) {
                order.append(ch.channel)
            }
        }
        order.removeAll { $0 == source }
        if let targetIdx = order.firstIndex(of: target) {
            order.insert(source, at: targetIdx)
        } else {
            order.append(source)
        }
        cameras[i].channelOrder = order
        save()
    }

    /// Promote a channel to the **primary** slot of the channel order.
    /// In the Spotlight grid this means the big top-left tile. Equivalent
    /// to dragging the chosen tile to index 0 in the persisted order;
    /// surfaced as a dedicated helper so the right-click "Make primary"
    /// action and the control-bar primary picker can share one entry
    /// point. The previous primary slides one slot to the right (becomes
    /// the first sub-spotlight in the new spotlight layout).
    public func setPrimary(deviceID: UUID, channel: Int, allChannels: [ChannelStatus]) {
        guard let i = cameras.firstIndex(where: { $0.id == deviceID }) else { return }
        var order = cameras[i].channelOrder
        if order.isEmpty {
            order = allChannels.map(\.channel)
        } else {
            for ch in allChannels where !order.contains(ch.channel) {
                order.append(ch.channel)
            }
        }
        order.removeAll { $0 == channel }
        order.insert(channel, at: 0)
        cameras[i].channelOrder = order
        save()
    }

    /// The currently-primary channel ID for a device, or nil when no
    /// order has been set yet (caller can default to the first natural
    /// channel in that case).
    public func primaryChannel(for deviceID: UUID) -> Int? {
        cameras.first(where: { $0.id == deviceID })?.channelOrder.first
    }

    public func session(for id: CameraEntry.ID) -> CameraSession? {
        if let s = sessions[id] { return s }
        guard let entry = cameras.first(where: { $0.id == id }),
              let password = keychainStore.password(for: id) else { return nil }
        // Here, so that no Reconnect or new password can make a real camera of it.
        if let sample = places.sample {
            let session = CameraSession(
                entry: entry, credentials: sample.credentials, urlSession: sample.urlSession, sample: sample)
            sessions[id] = session
            return session
        }
        let creds = CameraCredentials(
            host: entry.host,
            port: entry.port,
            username: entry.username,
            password: password,
            useHTTPS: entry.useHTTPS
        )
        let owner = PolicyOwner()
        let tlsPolicy = makeTLSPolicy(for: id, expecting: entry.tlsFingerprint, owner: owner)
        let session = CameraSession(entry: entry, credentials: creds, tlsPolicy: tlsPolicy)
        owner.session = session
        // Inject the store's persistent dual-lens override map so the
        // session can answer `isDualLens(channel:)` correctly when the
        // hub doesn't tell us via `typeInfo`.
        session.dualLensOverride = { [weak self] channel in
            self?.isDualLensOverride(deviceID: id, channel: channel) ?? false
        }
        // 0.7.0 Phase 4b — back-channel from the session to the
        // store so a UID captured on first successful Baichuan
        // login lands in `cameras.json`. Same closure shape as
        // `dualLensOverride` to keep the wiring uniform.
        session.onUIDObserved = { [weak self] uid in
            self?.recordUID(uid, for: id)
        }
        // 0.9.0 A4 — back-channel: persist the control plane the session
        // actually connected over (notably `.baichuan` after a web-API-off
        // fallback) so the next connect can skip the 80/443 probes. Same
        // closure shape as `onUIDObserved`; idempotent on the store side.
        session.onControlTransportObserved = { [weak self] transport in
            self?.recordControlTransport(transport, for: id)
        }
        sessions[id] = session
        return session
    }

    /// Per-camera TLS pinning policy. First-use HTTPS handshake
    /// records the leaf cert's fingerprint to the entry; subsequent
    /// mismatches surface via `pendingTrustChange` so a SwiftUI sheet
    /// can present the user's "Trust new cert" / "Cancel" choice.
    /// HTTP-only entries fall through to `alwaysAccept` since the
    /// delegate is never consulted on plain HTTP.
    private func makeTLSPolicy(for id: CameraEntry.ID, expecting fingerprint: String?, owner: PolicyOwner) -> TLSPinningPolicy {
        // Weak self avoids retain cycles; the policy is held by the
        // CGIClient's URLSession delegate for the session lifetime.
        TLSPinningPolicy(
            expectedFingerprint: fingerprint,
            onObserved: { [weak self] fp in
                Task { @MainActor [weak self] in
                    self?.recordTLSFingerprint(fp, for: id)
                }
            },
            onMismatch: { [weak self] expected, observed in
                Task { @MainActor [weak self] in
                    self?.certificateChanged(
                        TrustChangeRequest(deviceID: id, expected: expected, observed: observed), in: owner.session
                    )
                }
            }
        )
    }

    /// The session that uses a policy. The policy is made first.
    @MainActor
    private final class PolicyOwner {
        weak var session: CameraSession?
    }

    /// Asks whether to trust the new certificate, unless the person already
    /// said yes here or on another device.
    func certificateChanged(_ change: TrustChangeRequest, in session: CameraSession?) {
        guard let camera = cameras.first(where: { $0.id == change.deviceID }) else { return }
        guard camera.tlsFingerprint == change.observed else {
            pendingTrustChange = change
            return
        }
        if pendingTrustChange?.deviceID == camera.id { pendingTrustChange = nil }
        // A session that ended reports it, too, as it signs out.
        if let session, sessions[camera.id] === session { rebuildSession(for: camera.id) }
    }

    /// Persist the just-observed leaf-cert fingerprint to the entry.
    /// Never replaces one: only the person can, with "Trust new cert".
    public func recordTLSFingerprint(_ fingerprint: String, for id: CameraEntry.ID) {
        guard let i = cameras.firstIndex(where: { $0.id == id }) else { return }
        guard cameras[i].tlsFingerprint == nil else { return }
        cameras[i].tlsFingerprint = fingerprint
        saveQuietly()
    }

    /// 0.7.0 Phase 4b — persist the Reolink UID observed
    /// during the camera's first successful Baichuan login.
    /// Idempotent: writing the same UID is a no-op, so the
    /// CameraSession hook can call it on every login without
    /// thrashing iCloud sync. The UID is never shown to the user
    /// — see `CameraEntry.uid`.
    public func recordUID(_ uid: String, for id: CameraEntry.ID) {
        guard !uid.isEmpty else { return }
        guard let i = cameras.firstIndex(where: { $0.id == id }) else { return }
        guard cameras[i].uid != uid else { return }
        cameras[i].uid = uid
        saveQuietly()
    }

    /// 0.9.0 A4 — persist the control plane the session connected over (e.g.
    /// `.baichuan` after a web-API-off fallback) so the next connect for this
    /// camera goes straight to the right transport. Idempotent: re-writing the
    /// same transport is a no-op, so the session hook can fire on every connect
    /// without thrashing iCloud sync. Non-credential, non-hostname metadata
    /// (AGENTS.md §3/§7). GitHub #76.
    public func recordControlTransport(_ transport: ControlTransport, for id: CameraEntry.ID) {
        guard let i = cameras.firstIndex(where: { $0.id == id }) else { return }
        guard cameras[i].controlTransport != transport else { return }
        cameras[i].controlTransport = transport
        saveQuietly()
    }

    /// "Trust new certificate": from now on, only the one the person was shown.
    /// Also starts a new session, because the old one expects the old one.
    func trust(_ fingerprint: String, for id: CameraEntry.ID) {
        guard let i = cameras.firstIndex(where: { $0.id == id }) else { return }
        cameras[i].tlsFingerprint = fingerprint
        guard save() else { return }
        rebuildSession(for: id)
    }

    /// Latest TLS trust-change event for the foreground UI to surface
    /// as a sheet. The view that observes this resets it to nil after
    /// the user chooses (accept new cert / cancel).
    public var pendingTrustChange: TrustChangeRequest?

    /// 0.6.0 Slice 15c — list-persistence carve-out. Forwards
    /// load/save through `CameraListPersistence`. The previous inline
    /// helpers are gone; the side effects on `cameras` / `selection`
    /// stay here because they touch CameraStore's observable surface.
    private func load() {
        do {
            let stored = try listPersistence.load(savesOldList: true)
            hasSeenList = stored != nil
            show(stored ?? [])
        } catch {
            listIsUnreadable = true
        }
        reopenLastCamera(in: cameras)
    }

    private func reopenLastCamera(in list: [CameraEntry]) {
        guard selection == nil, let id = preferences.lastViewedCameraID,
              list.contains(where: { $0.id == id }) else { return }
        selection = .device(id)
    }

    /// Takes over a list that was just read or saved.
    private func show(_ entries: [CameraEntry]) {
        // Removed on another device. A list that may be missing some doesn't say that.
        if listPersistence.lastReadWasComplete, let open = selection?.deviceID,
           cameras.contains(where: { $0.id == open }), !entries.contains(where: { $0.id == open }) {
            selection = nil
        }
        if isUsersHome, saved != entries {
            let removed = listPersistence.lastReadWasComplete
                ? (saved ?? []).map(\.id).filter { id in !entries.contains { $0.id == id } } : []
            if !removed.isEmpty { Task { await TVCredentialSync.remove(removed, from: self) } }
            TVCredentialSync.camerasChanged(store: self)
        }
        cameras = entries
        saved = entries
        committed = entries
        SharedContainer.camerasAreListed(entries.map(\.id))
        for entry in entries {
            guard let session = sessions[entry.id] else { continue }
            // Here or on another device, its address was changed. The screen makes a new session.
            if !session.entry.isReached(like: entry) {
                sessions[entry.id] = nil
                Task { await session.disconnect() }
            }
            session.entry.displayName = entry.displayName
        }
        #if os(iOS)
        if isUsersHome { WatchLink.shared.sendSoon() }
        #endif
        removeStrayPictures()
    }

    /// Cameras also leave the list on other devices, or while the app is
    /// closed. A list that may be missing some says nothing about that.
    private func removeStrayPictures() {
        guard listPersistence.lastReadWasComplete, let saved else {
            // A camera can come back for a moment here, so the same list counts as new again.
            picturesKeptFor = nil
            return
        }
        let ids = Set(saved.map(\.id))
        guard ids != picturesKeptFor else { return }
        picturesKeptFor = ids
        // Left open, one would take a new picture of a camera that was removed.
        for (id, session) in sessions where !ids.contains(id) {
            sessions[id] = nil
            Task { await session.disconnect() }
        }
        pictureCleanup = Task { [purgePictures, previous = pictureCleanup] in
            await previous?.value
            // The list can have changed meanwhile. This would remove a new camera's pictures.
            guard self.saved.map({ Set($0.map(\.id)) }) == ids else {
                // Not done, so the same list must count as new when it comes back.
                if self.picturesKeptFor == ids { self.picturesKeptFor = nil }
                return
            }
            await purgePictures(ids)
        }
    }

    /// Whether `stored` was made without the cameras that were added here.
    /// One that has any of them came from our own list, so what it lacks was removed.
    private func isLateList(_ stored: [CameraEntry]) -> Bool {
        guard startedList, let saved, !saved.isEmpty else { return false }
        return Set(stored.map(\.id)).isDisjoint(with: saved.map(\.id))
    }

    /// `stored` with what changed here since we last read it. If both sides
    /// changed a camera, ours wins, except that a new address stays when only they
    /// have one. A camera that either side removed stays removed.
    /// A camera that both sides added isn't there twice: theirs stays.
    private func merged(into stored: [CameraEntry]) -> [CameraEntry] {
        let base = isLateList(stored) ? [] : saved ?? []
        let added = cameras.filter { ours in !(stored + base).contains { $0.id == ours.id } }
        let list = stored.compactMap { theirs -> CameraEntry? in
            let old = base.first { $0.id == theirs.id }
            guard var ours = cameras.first(where: { $0.id == theirs.id }) else {
                return old == nil ? theirs.trusting(added.first { $0.isAt(theirs) }) : nil
            }
            guard ours != old else { return theirs }
            if let old, ours.isReached(like: old), !theirs.isReached(like: old) {
                ours.move(to: theirs)
                // The certificate there, not the one at the old address.
                ours.tlsFingerprint = theirs.tlsFingerprint ?? ours.tlsFingerprint
            }
            // Ours has none because the person cleared it, or because we never saw theirs.
            return old?.tlsFingerprint == nil ? ours.trusting(theirs) : ours
        }
        return list + added.filter { ours in !list.contains { $0.isAt(ours) } }
    }

    private func write() throws {
        var wasRead = false
        // Without `saved` the cameras aren't on screen yet, so "no cameras" would be wrong.
        defer { listIsUnreadable = !wasRead || saved == nil }
        var isNew = false
        var changedElsewhere = false
        let list = try listPersistence.update(known: saved ?? []) { stored in
            wasRead = true
            guard let stored else {
                isNew = true
                return cameras
            }
            changedElsewhere = saved != nil && stored != saved
            return merged(into: stored)
        }
        show(list)
        hasSeenList = true
        if isNew { startedList = true }
        if changedElsewhere { startedList = false }
    }

    /// Saves a change the person made. If that fails, undoes and reports it.
    @discardableResult
    private func save() -> Bool {
        do {
            try write()
            return true
        } catch {
            cameras = committed
            listSaveFailed = true
            return false
        }
    }

    /// Saves what the app noted by itself. If that fails, the value stays
    /// for this run and goes along with the next change.
    private func saveQuietly() {
        try? write()
        committed = cameras
    }

    /// Pull the latest JSON from storage and rebuild the in-memory model
    /// only if it isn't what we last read or saved. Called by
    /// the iCloud metadata-query handler when another device pushes a
    /// change, and to try again when the list couldn't be read. Preserves
    /// the user's current `selection` so a remote update doesn't yank the
    /// focus away mid-interaction.
    public func reloadFromStorageIfChanged() {
        let stored: [CameraEntry]?
        do {
            stored = try listPersistence.load(known: saved ?? [], savesOldList: true)
        } catch {
            listIsUnreadable = true
            return
        }
        listIsUnreadable = false
        guard let stored else { return }
        hasSeenList = true
        guard stored != saved else {
            // At launch iCloud may not have answered yet. Now it may have.
            removeStrayPictures()
            if isUsersHome, listPersistence.lastReadWasComplete { Task { await TVCredentialSync.remove([], from: self) } }
            return
        }
        if isLateList(stored) {
            saveQuietly()
            return
        }
        // The first list read after launch can be our own, so it proves nothing.
        if saved != nil { startedList = false }
        if hasNoList { reopenLastCamera(in: stored) }
        show(stored)
    }
}

extension String {
    func matches(search: String) -> Bool {
        range(of: search, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}
