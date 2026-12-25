import Foundation
import CloudKit
import OSLog
import ReolinkAPI

/// Publishes / removes encrypted camera credentials in the user's private
/// CloudKit database. Mirrors `CloudKitMotionEventPublisher`'s entitlement
/// + account guards. Never logs the password.
public actor CloudKitCameraCredentialPublisher {
    private let containerID: String
    private let log = Logger(subsystem: "com.reolens.Reolens", category: "CredentialSync")

    public init(containerID: String = "iCloud.com.reolens.Reolens") {
        self.containerID = containerID
    }

    /// Returns whether iCloud saved every record.
    public func publish(_ credentials: [CameraCredential]) async -> Bool {
        guard !credentials.isEmpty else { return true }
        guard let db = await authorizedDatabase() else { return false }
        do {
            // `.allKeys` upserts each stable-ID record; non-atomic so one
            // failure doesn't drop the rest.
            let (saved, _) = try await db.modifyRecords(
                saving: credentials.map { $0.toRecord() },
                deleting: [],
                savePolicy: .allKeys,
                atomically: false
            )
            for case .failure(let error) in saved.values { throw error }
            // Count only — NEVER the password (AGENTS.md §3 / §11).
            log.info("Published \(credentials.count, privacy: .public) encrypted camera credential(s)")
            return true
        } catch {
            log.warning("Credential publish failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Remove every stored password, including those of cameras that are no
    /// longer in the list. Returns whether they are all gone from iCloud.
    public func deleteAll(cameraIDs: [UUID]) async -> Bool {
        guard let db = await authorizedDatabase() else { return false }
        do {
            // A record saved a moment ago may not be searchable yet, so the
            // listed cameras are deleted whether or not the query finds them.
            var ids = Set(cameraIDs.map { CKRecord.ID(recordName: CameraCredential.recordName(for: $0)) })
            let query = CKQuery(recordType: CameraCredential.recordType, predicate: NSPredicate(value: true))
            var page: (matchResults: [(CKRecord.ID, Result<CKRecord, any Error>)], queryCursor: CKQueryOperation.Cursor?)
            do {
                page = try await db.records(matching: query, desiredKeys: [])
            } catch let error as CKError where error.code == .unknownItem {
                // iCloud doesn't know this record type, so nothing was ever stored.
                return true
            }
            ids.formUnion(page.matchResults.map { $0.0 })
            while let cursor = page.queryCursor {
                page = try await db.records(continuingMatchFrom: cursor, desiredKeys: [])
                ids.formUnion(page.matchResults.map { $0.0 })
            }
            guard !ids.isEmpty else { return true }
            let (_, deleted) = try await db.modifyRecords(saving: [], deleting: Array(ids), savePolicy: .allKeys, atomically: false)
            // Non-atomic, so one refused record doesn't throw by itself.
            for case .failure(let error) in deleted.values where (error as? CKError)?.code != .unknownItem {
                throw error
            }
            log.info("Removed \(ids.count, privacy: .public) camera credential(s) from CloudKit")
            return true
        } catch {
            log.warning("Credential delete failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Shared availability + iCloud-account guard, returning the private
    /// DB only when it's safe to write. Mirrors the motion publisher.
    private func authorizedDatabase() async -> CKDatabase? {
        guard CloudKitAvailability.canUseCloudKit(containerID: containerID) else {
            log.info("CloudKit unavailable; skipping credential sync")
            return nil
        }
        switch CloudKitAccountIdentityGuard.decide() {
        case .accountChanged:
            log.error("Skipping credential sync: iCloud account identity changed")
            return nil
        case .unavailable:
            log.info("Skipping credential sync: no iCloud identity token")
            return nil
        case .allow:
            break
        case .enrollAndAllow(let hash):
            CloudKitAccountIdentityGuard.enroll(hash: hash)
        }
        return CKContainer(identifier: containerID).privateCloudDatabase
    }
}
