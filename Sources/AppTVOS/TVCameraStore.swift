import CloudKit
import Foundation
import Observation
import OSLog
import ReolinkAPI

private let log = Logger(subsystem: "com.reolens.tvOS", category: "cameras")

/// One camera on the TV. A Home Hub or NVR has one tile per channel.
struct TVTile: Identifiable, Hashable, Sendable {
    let cameraID: UUID
    let channel: Int
    let name: String

    var id: String { "\(cameraID)-\(channel)" }
}

/// The cameras the user shared from an iPhone or Mac. Everything here,
/// passwords included, stays in memory (AGENTS.md §4).
@MainActor
@Observable
final class TVCameraStore {
    /// `unavailable` and `restricted` are problems with the iCloud account,
    /// `failed` with the connection.
    enum State: Equatable { case loading, noAccount, unavailable, restricted, nothingShared, failed, ready }

    private(set) var state = State.loading

    /// Sorted by name. Only cameras that came with their details.
    private var shared: [CameraCredential] = []
    /// Each hub's cameras, from the last time it answered.
    private var hubChannels: [UUID: [ChannelStatus]] = [:]
    /// The cameras that were asked with the details they have now.
    @ObservationIgnored private var asked: Set<UUID> = []
    @ObservationIgnored private var isChecking = false

    /// Goes up with every load. A load whose number is no longer the latest
    /// drops its answers.
    @ObservationIgnored private var latestLoad = 0
    /// What the latest load is asking the cameras.
    @ObservationIgnored private var cameraRequests: Task<Void, Never>?
    /// Someone else may be signed in, so the cameras go before the next fetch.
    @ObservationIgnored private var accountMayDiffer = false

    @ObservationIgnored private let accountStatus: @Sendable () async -> CKAccountStatus
    @ObservationIgnored private let fetch: @Sendable () async throws -> TVCloud.Fetched
    @ObservationIgnored private let channels: @Sendable (CameraCredential) async -> [ChannelStatus]

    init(
        accountStatus: @escaping @Sendable () async -> CKAccountStatus = TVCloud.accountStatus,
        fetch: @escaping @Sendable () async throws -> TVCloud.Fetched = TVCloud.fetch,
        channels: @escaping @Sendable (CameraCredential) async -> [ChannelStatus] = TVCloud.channels
    ) {
        self.accountStatus = accountStatus
        self.fetch = fetch
        self.channels = channels
    }

    var tiles: [TVTile] { shared.flatMap(tiles(for:)) }

    func credential(for cameraID: UUID) -> CameraCredential? {
        shared.first { $0.cameraID == cameraID }
    }

    /// Loads the cameras, then looks for changes: about once a minute, and
    /// every 10 seconds while there are none, so they appear by themselves
    /// after sharing is turned on.
    func keepLooking(sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async {
        await load()
        var waits = 0
        while (try? await sleep(.seconds(10))) != nil {
            waits += 1
            if state != .ready || waits.isMultiple(of: 6) { await refresh() }
        }
    }

    /// For the button. A second press while a check runs does nothing.
    func checkAgain() async {
        guard !isChecking else { return }
        isChecking = true
        await load()
        isChecking = false
    }

    /// Looks at the list again, and asks every camera again.
    func load() async {
        asked = []
        await refresh()
    }

    /// Shows one tile per shared camera at once, then asks the cameras for
    /// their channels at the same time, so one that is off doesn't hold up the
    /// others. Leaves out the cameras it already asked with the same details:
    /// they lock an account after a few refused sign-ins.
    func refresh() async {
        latestLoad += 1
        let thisLoad = latestLoad
        // The cameras may belong to an account that has signed out. `clear`
        // only runs during a load, so this comes before every clearing.
        cameraRequests?.cancel()

        await loadList(thisLoad)

        // Even without a new list: the requests canceled above still need an
        // answer, or a hub would stay one tile.
        guard thisLoad == latestLoad, !Task.isCancelled else { return }
        let requests = Task { await askCameras(thisLoad) }
        cameraRequests = requests
        await withTaskCancellationHandler { await requests.value } onCancel: { requests.cancel() }
    }

    private func loadList(_ thisLoad: Int) async {
        let account = await accountStatus()
        guard thisLoad == latestLoad else { return }
        switch account {
        case .noAccount:
            clear(.noAccount)
            return
        case .restricted:
            clear(.restricted)
            return
        case .temporarilyUnavailable:
            // The same account, not ready yet. Apple says to keep its data.
            if shared.isEmpty { state = .unavailable }
            return
        default:
            break
        }
        if accountMayDiffer { clear(.loading) }

        let failed: Set<String>
        do {
            let fetched = try await fetch()
            guard thisLoad == latestLoad else { return }
            failed = fetched.failed
            let kept = shared.filter { failed.contains(CameraCredential.recordName(for: $0.cameraID)) }
            let before = shared
            shared = (fetched.credentials + kept)
                .filter { $0.camera != nil }
                .sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
            // New details, and a camera that was away, need a new answer.
            asked.formIntersection(before.filter(shared.contains).map(\.cameraID))
        } catch {
            // Leaving the app cancels a load. That isn't a problem to show.
            guard thisLoad == latestLoad, !Task.isCancelled else { return }
            log.warning("Camera list fetch failed: \(error.localizedDescription, privacy: .public)")
            switch (error as? CKError)?.code {
            case .notAuthenticated: clear(.noAccount)
            case .accountTemporarilyUnavailable where shared.isEmpty: state = .unavailable
            default: if shared.isEmpty { state = .failed }
            }
            return
        }
        guard !shared.isEmpty else {
            state = failed.isEmpty ? .nothingShared : .failed
            return
        }
        state = .ready
    }

    private func askCameras(_ thisLoad: Int) async {
        await withTaskGroup(of: (UUID, [ChannelStatus]).self) { group in
            for credential in shared where !asked.contains(credential.cameraID) {
                group.addTask { [channels] in (credential.cameraID, await channels(credential)) }
            }
            for await (id, answer) in group where thisLoad == latestLoad {
                // Leaving the app cuts requests off before their answer.
                if !Task.isCancelled { asked.insert(id) }
                guard !answer.isEmpty else { continue }
                // Hubs report empty slots too, with no name and no type.
                hubChannels[id] = answer.filter { $0.name?.isEmpty == false || $0.typeInfo?.isEmpty == false }
            }
        }
    }

    /// Clears the cameras and passwords, then loads again. `load()` does the
    /// clearing, because iCloud also reports a change when the same account is
    /// only away for a moment.
    func accountChanged() async {
        accountMayDiffer = true
        await load()
    }

    private func clear(_ newState: State) {
        shared = []
        hubChannels = [:]
        accountMayDiffer = false
        state = newState
    }

    private func name(_ credential: CameraCredential) -> String {
        credential.camera?.displayName ?? ""
    }

    private func tiles(for credential: CameraCredential) -> [TVTile] {
        let id = credential.cameraID
        let order = credential.camera?.channelOrder ?? []
        guard let channels = hubChannels[id], !channels.isEmpty else {
            return [TVTile(cameraID: id, channel: order.first ?? 0, name: name(credential))]
        }
        // The user's order first, then the rest by number.
        func rank(_ channel: ChannelStatus) -> (Int, Int) {
            (order.firstIndex(of: channel.channel) ?? order.count, channel.channel)
        }
        return channels.sorted { rank($0) < rank($1) }.map { channel in
            let name = channel.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Camera \(channel.channel + 1)"
            return TVTile(cameraID: id, channel: channel.channel, name: name)
        }
    }
}
