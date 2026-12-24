import Foundation
import CloudKit

/// What Apple TV needs to show one camera: how to reach it, and its
/// password. The iPhone and Mac apps write these records and Apple TV reads
/// them, because tvOS has no iCloud Drive and no iCloud Keychain.
///
/// Rules (AGENTS.md §3, §4, §5, §11):
/// - The password and the camera's details go in `CKRecord.encryptedValues`,
///   in the user's private CloudKit database. CloudKit encrypts them with
///   keys from the user's own iCloud account. There is no Reolens server.
/// - Sharing is off until the user turns it on (see `TVCredentialSync`).
/// - Never log these values. Never write them to a file or `UserDefaults`.
///   Apple TV keeps them in memory only.
///
/// CloudKit fixes a field's encryption when the field is created, and
/// Production refuses fields it doesn't know. See `CloudKit/README.md`.
public struct CameraCredential: Sendable, Equatable {
    /// What Apple TV needs to connect. Stored as JSON in one encrypted field.
    /// Add optional fields freely. Never rename or remove one.
    public struct Camera: Codable, Sendable, Equatable {
        public var displayName: String
        public var host: String
        public var port: Int
        public var username: String
        public var useHTTPS: Bool
        public var tlsFingerprint: String?
        public var preferredCodec: VideoCodec
        public var channelOrder: [Int]

        public init(
            displayName: String,
            host: String,
            port: Int,
            username: String,
            useHTTPS: Bool,
            tlsFingerprint: String? = nil,
            preferredCodec: VideoCodec = .h264,
            channelOrder: [Int] = []
        ) {
            self.displayName = displayName
            self.host = host
            self.port = port
            self.username = username
            self.useHTTPS = useHTTPS
            self.tlsFingerprint = tlsFingerprint
            self.preferredCodec = preferredCodec
            self.channelOrder = channelOrder
        }
    }

    public let cameraID: UUID
    public let password: String
    /// `nil` in records from 0.10, which carry only the password.
    public let camera: Camera?

    public init(cameraID: UUID, password: String, camera: Camera? = nil) {
        self.cameraID = cameraID
        self.password = password
        self.camera = camera
    }

    public static let recordType = "CameraCredential"

    public enum RecordKey {
        public static let cameraID = "cameraID"
        /// Only in `record.encryptedValues`, never a plain field.
        public static let password = "password"
        /// Only in `record.encryptedValues`, never a plain field.
        public static let camera = "camera"
    }

    /// Stable record name per camera so a re-publish replaces in place.
    public static func recordName(for cameraID: UUID) -> String {
        "cred-\(cameraID.uuidString)"
    }

    public func toRecord(in zone: CKRecordZone.ID = .default) -> CKRecord {
        let recordID = CKRecord.ID(recordName: Self.recordName(for: cameraID), zoneID: zone)
        let record = CKRecord(recordType: Self.recordType, recordID: recordID)
        record[RecordKey.cameraID] = cameraID.uuidString as NSString
        record.encryptedValues[RecordKey.password] = password as NSString
        // Without details, leave the field out: Production refuses the whole
        // record until the field exists there.
        if let camera, let data = try? JSONEncoder().encode(camera) {
            record.encryptedValues[RecordKey.camera] = data as NSData
        }
        return record
    }

    public static func decode(record: CKRecord) -> CameraCredential? {
        guard record.recordType == Self.recordType,
              let idString = record[RecordKey.cameraID] as? String,
              let id = UUID(uuidString: idString),
              let password = record.encryptedValues[RecordKey.password] as? String
        else { return nil }
        let details = record.encryptedValues[RecordKey.camera] as? Data
        return CameraCredential(
            cameraID: id,
            password: password,
            camera: details.flatMap { try? JSONDecoder().decode(Camera.self, from: $0) }
        )
    }
}
