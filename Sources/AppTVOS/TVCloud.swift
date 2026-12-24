import CloudKit
import Foundation
import OSLog
import ReolinkAPI

private let log = Logger(subsystem: "com.reolens.tvOS", category: "cloud")

enum TVCloud {
    /// Kept for the app's lifetime: iCloud posts `.CKAccountChanged` only
    /// while a container exists.
    static let container = CKContainer(identifier: "iCloud.com.reolens.Reolens")

    /// `failed` holds the names of records that iCloud listed but couldn't send.
    typealias Fetched = (credentials: [CameraCredential], failed: Set<String>)

    @Sendable static func accountStatus() async -> CKAccountStatus {
        (try? await container.accountStatus()) ?? .couldNotDetermine
    }

    @Sendable static func fetch() async throws -> Fetched {
        let db = container.privateCloudDatabase
        let query = CKQuery(recordType: CameraCredential.recordType, predicate: NSPredicate(value: true))
        do {
            let results = try await allPages {
                let p = try await db.records(matching: query); return (p.matchResults, p.queryCursor)
            } next: {
                let p = try await db.records(continuingMatchFrom: $0); return (p.matchResults, p.queryCursor)
            }
            return try decode(results)
        } catch let error as CKError where error.code == .unknownItem {
            return ([], [])
        }
    }

    /// One record that fails doesn't hide the others. Throws only when
    /// records failed and none could be read.
    static func decode(_ results: [(CKRecord.ID, Result<CKRecord, any Error>)]) throws -> Fetched {
        var fetched: Fetched = ([], [])
        var lastError: (any Error)?
        for (id, result) in results {
            switch result {
            case .success(let record):
                if let credential = CameraCredential.decode(record: record) {
                    fetched.credentials.append(credential)
                }
            case .failure(let error):
                log.warning("Camera record failed: \(error.localizedDescription, privacy: .public)")
                fetched.failed.insert(id.recordName)
                lastError = error
            }
        }
        if fetched.credentials.isEmpty, let lastError { throw lastError }
        return fetched
    }

    static func allPages<Item, Cursor>(
        first: () async throws -> ([Item], Cursor?),
        next: (Cursor) async throws -> ([Item], Cursor?)
    ) async throws -> [Item] {
        var (items, cursor) = try await first()
        while let c = cursor {
            let page = try await next(c)
            items += page.0
            cursor = page.1
        }
        return items
    }

    /// Asks up to three times. After one missed answer, a hub would show as
    /// a single camera until the next look.
    static func retrying<Answer>(pause: Duration = .seconds(2), _ ask: () async throws -> Answer) async throws -> Answer {
        var triesLeft = 3
        while true {
            // Checked before each try: `CGIClient` signs in even when canceled.
            try Task.checkCancellation()
            do {
                return try await ask()
            } catch {
                triesLeft -= 1
                // Cameras lock an account after a few refused sign-ins.
                if case ReolinkClientError.loginFailed = error { triesLeft = 0 }
                guard triesLeft > 0 else {
                    // Not `String(describing:)`: a URLError lists the address.
                    log.warning("Camera didn't list its channels: \(error.localizedDescription, privacy: .public)")
                    throw error
                }
                try? await Task.sleep(for: pause)
            }
        }
    }

    /// Whether the camera may have seen the password. Only errors from before
    /// that are listed, so anything unknown counts as an answer.
    static func wasReached(_ error: any Error) -> Bool {
        if error is CancellationError { return false }
        return switch (error as? URLError)?.code {
        // shortcut: a camera that takes the password and then stays silent
        // times out too. Tell the two apart if a camera ever does that.
        case .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet,
             .secureConnectionFailed, .cancelled: false
        default: true
        }
    }

    /// `nil` if the camera couldn't be reached. Empty if it's a single camera,
    /// or answered with anything other than its channels.
    @Sendable static func channels(_ credential: CameraCredential) async -> [ChannelStatus]? {
        guard let camera = credential.camera else { return [] }
        let client = CGIClient(
            credentials: CameraCredentials(host: camera.host, port: camera.port, username: camera.username, password: credential.password, useHTTPS: camera.useHTTPS),
            tlsPolicy: TLSPinningPolicy(expectedFingerprint: camera.tlsFingerprint, onObserved: { _ in }, onMismatch: { _, _ in }))
        let found: [ChannelStatus]?
        do {
            found = try await retrying {
                let info = try await client.send(Commands.getDevInfo(), as: DeviceInfoEnvelope.self)
                guard info.DevInfo.isNVR else { return [] }
                return try await client.send(Commands.getChannelStatus(), as: ChannelStatusEnvelope.self).status
            }
        } catch {
            found = wasReached(error) ? [] : nil
        }
        // In its own task, so leaving the app during a load still signs out.
        await Task { await client.logout() }.value
        return found
    }
}
