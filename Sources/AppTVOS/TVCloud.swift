import CloudKit
import Foundation
import ReolinkAPI

enum TVCloud {
    static let container = "iCloud.com.reolens.Reolens"

    @Sendable static func accountStatus() async -> CKAccountStatus {
        (try? await CKContainer(identifier: container).accountStatus()) ?? .couldNotDetermine
    }

    @Sendable static func fetch() async throws -> [CameraCredential] {
        let db = CKContainer(identifier: container).privateCloudDatabase
        let query = CKQuery(recordType: CameraCredential.recordType, predicate: NSPredicate(value: true))
        do {
            let results = try await allPages {
                let p = try await db.records(matching: query); return (p.matchResults, p.queryCursor)
            } next: {
                let p = try await db.records(continuingMatchFrom: $0); return (p.matchResults, p.queryCursor)
            }
            return results.compactMap { (try? $0.1.get()).flatMap(CameraCredential.decode) }
        } catch let error as CKError where error.code == .unknownItem {
            return []
        }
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

    @Sendable static func channels(_ credential: CameraCredential) async -> [ChannelStatus] {
        guard let camera = credential.camera else { return [] }
        let client = CGIClient(
            credentials: CameraCredentials(host: camera.host, port: camera.port, username: camera.username, password: credential.password, useHTTPS: camera.useHTTPS),
            tlsPolicy: TLSPinningPolicy(expectedFingerprint: camera.tlsFingerprint, onObserved: { _ in }, onMismatch: { _, _ in }))
        var found: [ChannelStatus] = []
        if let info = try? await client.send(Commands.getDevInfo(), as: DeviceInfoEnvelope.self), info.DevInfo.isNVR,
           let status = try? await client.send(Commands.getChannelStatus(), as: ChannelStatusEnvelope.self) {
            found = status.status
        }
        await client.logout()
        return found
    }
}
