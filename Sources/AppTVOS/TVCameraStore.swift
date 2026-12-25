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

extension CameraCredential {
    /// Changes with whatever a connection needs, so not with the name or the
    /// order. A hash, so that nobody keeps a password only to compare it.
    var connection: Int {
        [password, camera?.host, camera?.port.description, camera?.username,
         camera?.useHTTPS.description, camera?.preferredCodec.rawValue].hashValue
    }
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
    /// The cameras that listed their channels or refused the password, with the
    /// `connection` they were asked with. `refused` is when, if they did.
    @ObservationIgnored private var answered: [UUID: (connection: Int, refused: ContinuousClock.Instant?)] = [:]
    /// The `connection` of each camera whose last login failed. See `isRefusal`.
    @ObservationIgnored private var failedLogins: [UUID: Int] = [:]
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
    @ObservationIgnored private let channels: @Sendable (CameraCredential) async throws -> [ChannelStatus]
    @ObservationIgnored private let now: () -> ContinuousClock.Instant

    init(
        accountStatus: @escaping @Sendable () async -> CKAccountStatus = TVCloud.accountStatus,
        fetch: @escaping @Sendable () async throws -> TVCloud.Fetched = TVCloud.fetch,
        channels: @escaping @Sendable (CameraCredential) async throws -> [ChannelStatus] = TVCloud.channels,
        now: @escaping () -> ContinuousClock.Instant = { .now }
    ) {
        self.accountStatus = accountStatus
        self.fetch = fetch
        self.channels = channels
        self.now = now
    }

    var tiles: [TVTile] { shared.flatMap(tiles(for:)) }

    func credential(for cameraID: UUID) -> CameraCredential? {
        shared.first { $0.cameraID == cameraID }
    }

    /// Loads the cameras, then looks for changes: about once a minute, and
    /// every 10 seconds while there are none, so they appear by themselves
    /// after sharing is turned on.
    func keepLooking(sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async {
        var lastLook = now()
        // Opening the app asks every camera, but a refused password rests as
        // long as in `CGIClient.firstRest`.
        answered = answered.filter { $0.value.refused.map { lastLook - $0 < .seconds(300) } ?? false }
        await refresh()
        while (try? await sleep(.seconds(10))) != nil {
            // Counted from the start of a look: a camera that stops answering
            // can make each one last most of a minute.
            guard state != .ready || now() - lastLook >= .seconds(60) else { continue }
            lastLook = now()
            await refresh()
        }
    }

    /// For the button. A second press while a check runs does nothing.
    func checkAgain() async {
        guard !isChecking else { return }
        isChecking = true
        await load()
        isChecking = false
    }

    /// For a press: looks at the list again, and asks every camera at once.
    func load() async {
        answered = [:]
        await refresh()
    }

    /// Shows one tile per shared camera at once, then asks the cameras for
    /// their channels at the same time, so one that is off doesn't hold up the
    /// others. Leaves out the ones in `answered`, unless their details changed:
    /// cameras lock an account after a few refused sign-ins.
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
            shared = (fetched.credentials + kept)
                .filter { $0.camera != nil }
                .sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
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
        await withTaskGroup(of: (CameraCredential, Result<[ChannelStatus], any Error>).self) { group in
            for credential in shared where answered[credential.cameraID]?.connection != credential.connection {
                group.addTask { [channels] in
                    do { return (credential, .success(try await channels(credential))) } catch { return (credential, .failure(error)) }
                }
            }
            for await (credential, result) in group where thisLoad == latestLoad {
                let id = credential.cameraID
                switch result {
                case .success(let channels):
                    answered[id] = (credential.connection, nil)
                    failedLogins[id] = nil
                    guard !channels.isEmpty else { continue }
                    // Hubs report empty slots too, with no name and no type.
                    hubChannels[id] = channels.filter { UInt8(exactly: $0.channel) != nil }
                        .filter { $0.name?.isEmpty == false || $0.typeInfo?.isEmpty == false }
                case .failure(let error) where isRefusal(error, of: credential):
                    answered[id] = (credential.connection, now())
                case .failure:
                    continue // The next look asks again.
                }
            }
        }
    }

    /// The rule of `CGIClient.noteFailedLogin`, whose count ends with each look:
    /// a plain "login failed" is a refusal the second time, because a hub that
    /// is starting up says it too.
    private func isRefusal(_ error: any Error, of credential: CameraCredential) -> Bool {
        guard let error = error as? ReolinkClientError else { return false }
        var loginFailed = false
        if case .loginFailed(let reason?) = error { loginFailed = reason.isLoginFailed }
        guard error.refusesLogin || loginFailed else { return false }
        let failedBefore = failedLogins.updateValue(credential.connection, forKey: credential.cameraID) == credential.connection
        return error.refusesLogin || failedBefore
    }

    /// Clears the cameras and passwords, then loads again. `refresh()` does the
    /// clearing, because iCloud also reports a change when the same account is
    /// only away for a moment.
    func accountChanged() async {
        accountMayDiffer = true
        await refresh()
    }

    private func clear(_ newState: State) {
        shared = []
        hubChannels = [:]
        // A camera that refused the password isn't asked again only because
        // the account was away.
        answered = answered.filter { $0.value.refused != nil }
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
