import CoreSpotlight
import Foundation
import Observation
import OSLog
import ReolinkAPI
import UniformTypeIdentifiers

private let log = Logger(subsystem: "com.reolens.Reolens", category: "EventSpotlight")

/// Described alerts in Spotlight, on the device that has the text. The index is a copy of
/// `EventDescriptions`: whatever is gone there, as after turning descriptions off, goes here.
/// Apple keeps it on this device. Never logged.
public actor EventSpotlight {
    public static let shared = EventSpotlight(saved: { await EventDescriptions.shared.all() }, index: SystemSpotlight())

    struct Item: Sendable, Equatable {
        let id: String
        let text: String
        let camera: String
        let kind: String
        let time: Date

        init(_ description: EventDescription) {
            let second = Int(description.time.timeIntervalSince1970.rounded(.down))
            id = "\(description.cameraID.uuidString)/\(description.channel)/\(description.detection.rawValue)/\(second)"
            text = description.text
            camera = description.cameraName
            kind = description.detection.label
            time = description.time
        }
    }

    private let saved: @Sendable () async -> [EventDescription]
    private let index: any SpotlightIndex
    /// Nil before the first change, and after one that failed. Then the index starts over.
    private var listed: [String: Item]?
    /// Nil until the camera list was read.
    private var cameras: Set<UUID>?
    private var observer: (any NSObjectProtocol)?
    private var isUpdating = false
    private var hasChanged = false

    init(saved: @escaping @Sendable () async -> [EventDescription], index: any SpotlightIndex) {
        self.saved = saved
        self.index = index
    }

    @MainActor private static var follower: Task<Void, Never>?

    /// Follows the camera list and what is saved, also without a window. For the store of the
    /// user, never for the demo's. Safe to call once per window.
    @MainActor
    public static func start(store: CameraStore) {
        guard follower == nil else { return }
        follower = Task {
            // A list that can't be read never looks like removed cameras.
            for await cameras in Observations({ store.camerasAreMissing ? nil : Set(store.cameras.map(\.id)) }) {
                if let cameras { await shared.follow(cameras) }
            }
        }
    }

    private func follow(_ cameras: Set<UUID>) async {
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: EventDescriptions.didChange, object: nil, queue: nil
            ) { [weak self] _ in
                Task { await self?.update() }
            }
        }
        await list(cameras)
    }

    func list(_ cameras: Set<UUID>) async {
        self.cameras = cameras
        await update()
    }

    /// One at a time. A change that comes during one is taken along right after it.
    public func update() async {
        hasChanged = true
        guard !isUpdating else { return }
        isUpdating = true
        while hasChanged {
            hasChanged = false
            await updateOnce()
        }
        isUpdating = false
    }

    private func updateOnce() async {
        guard let cameras else { return }
        let items = await saved().filter { cameras.contains($0.cameraID) }.map(Item.init)
        let wanted = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let before = listed
        // If this ends halfway, the next one starts over.
        listed = nil
        do {
            if let before {
                let gone = before.keys.filter { wanted[$0] == nil }
                if !gone.isEmpty { try await index.remove(gone) }
            } else {
                try await index.removeAll()
            }
            let new = items.filter { before?[$0.id] != $0 }
            if !new.isEmpty { try await index.add(new) }
            listed = wanted
        } catch {
            log.error("Failed to update Spotlight: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
        }
    }

    // MARK: - Opening

    /// Asks for what was chosen in Spotlight, by the same one-minute rule as a tap on the
    /// notification. False if it isn't one of these.
    public nonisolated static func handle(activity: NSUserActivity) -> Bool {
        guard activity.activityType == CSSearchableItemActionType,
              let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let target = target(for: id) else { return false }
        AppIntentFocus.request(target)
        return true
    }

    nonisolated static func target(for id: String, now: Date = Date()) -> AppIntentFocus.Target? {
        let parts = id.split(separator: "/")
        guard parts.count == 4, let camera = UUID(uuidString: String(parts[0])), let channel = Int(parts[1]),
              let second = TimeInterval(parts[3]) else { return nil }
        let time = Date(timeIntervalSince1970: second)
        return now.timeIntervalSince(time) < EventNotifier.liveTapThreshold
            ? .liveChannel(deviceID: camera, channelID: channel)
            : .recording(deviceID: camera, channelID: channel, at: time)
    }
}

/// The part of Spotlight that `EventSpotlight` uses, so tests can fake it.
protocol SpotlightIndex: Sendable {
    func add(_ items: [EventSpotlight.Item]) async throws
    func remove(_ ids: [String]) async throws
    func removeAll() async throws
}

struct SystemSpotlight: SpotlightIndex {
    /// Can't be read while an iPhone or iPad is locked. On a Mac, the login protects it.
    private var index: CSSearchableIndex {
        CSSearchableIndex(name: "descriptions", protectionClass: .complete)
    }

    func add(_ items: [EventSpotlight.Item]) async throws {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        try await index.indexSearchableItems(items.map(Self.searchable))
    }

    func remove(_ ids: [String]) async throws {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        try await index.deleteSearchableItems(withIdentifiers: ids)
    }

    func removeAll() async throws {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        // shortcut: also empties the app's other indexes, delete by identifier once there is one
        try await index.deleteAllSearchableItems()
    }

    static func searchable(_ item: EventSpotlight.Item) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = item.text
        attributes.contentDescription = "\(item.camera), \(item.time.formatted(date: .abbreviated, time: .shortened))"
        attributes.keywords = [item.camera, item.kind]
        attributes.contentCreationDate = item.time
        let searchable = CSSearchableItem(uniqueIdentifier: item.id, domainIdentifier: nil, attributeSet: attributes)
        // Also when the app isn't opened again.
        searchable.expirationDate = item.time.addingTimeInterval(EventDescriptions.kept)
        return searchable
    }
}
