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
    enum State: Equatable { case loading, noAccount, nothingShared, failed, ready }

    private(set) var state = State.loading

    /// Sorted by name. Only cameras that came with their details.
    private var shared: [CameraCredential] = []
    /// Each hub's cameras, from the last time it answered.
    private var hubChannels: [UUID: [ChannelStatus]] = [:]

    /// Goes up with every load. A load whose number is no longer the latest
    /// drops its answers.
    @ObservationIgnored private var latestLoad = 0

    @ObservationIgnored private let accountStatus: @Sendable () async -> CKAccountStatus
    @ObservationIgnored private let fetch: @Sendable () async throws -> [CameraCredential]
    @ObservationIgnored private let channels: @Sendable (CameraCredential) async -> [ChannelStatus]

    init(
        accountStatus: @escaping @Sendable () async -> CKAccountStatus = TVCloud.accountStatus,
        fetch: @escaping @Sendable () async throws -> [CameraCredential] = TVCloud.fetch,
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

    /// Shows one tile per shared camera at once, then asks every camera for
    /// its channels at the same time, so one that is off doesn't hold up the
    /// others.
    func load() async {
        latestLoad += 1
        let thisLoad = latestLoad

        let account = await accountStatus()
        guard thisLoad == latestLoad else { return }
        if account == .noAccount {
            shared = []
            hubChannels = [:]
            state = .noAccount
            return
        }
        do {
            let fetched = try await fetch()
            guard thisLoad == latestLoad else { return }
            shared = fetched
                .filter { $0.camera != nil }
                .sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
        } catch {
            // Leaving the app cancels a load. That isn't a problem to show.
            guard thisLoad == latestLoad, !Task.isCancelled else { return }
            log.warning("Camera list fetch failed: \(error.localizedDescription, privacy: .public)")
            if shared.isEmpty { state = .failed }
            return
        }
        state = shared.isEmpty ? .nothingShared : .ready

        await withTaskGroup(of: (UUID, [ChannelStatus]).self) { group in
            for credential in shared {
                group.addTask { [channels] in (credential.cameraID, await channels(credential)) }
            }
            for await (id, answer) in group where !answer.isEmpty && thisLoad == latestLoad {
                // Hubs report empty slots too, with no name and no type.
                hubChannels[id] = answer.filter { $0.name?.isEmpty == false || $0.typeInfo?.isEmpty == false }
            }
        }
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
