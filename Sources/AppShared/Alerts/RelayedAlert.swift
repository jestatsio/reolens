import CloudKit
import Foundation

/// The iPhone gets each relayed event twice: iOS hands the push to the
/// notification extension, which fills in the banner, and wakes the app,
/// which posts its own alert when the extension couldn't. These decide, for
/// one CloudKit record, whether the app has to post and what it replaces.
public enum RelayedAlert {
    /// App Group list of the record names the extension filled in, newest
    /// last. `NotificationService.swift` writes it under the same key.
    public static let enrichedRecordNamesKey = "nse.enrichedRecordNames"

    /// Whether the extension already showed the full alert for this record.
    /// No list means no: a second alert is better than none.
    public static func wasEnriched(_ recordName: String, in enriched: [String]?) -> Bool {
        enriched?.contains(recordName) ?? false
    }

    /// The relayed picture, or nil if the file is gone or isn't a picture: a
    /// Mac on an older version can relay a camera's error text. Read it right
    /// after the fetch, because the system regularly deletes CloudKit's files.
    public static func picture(at file: URL?) -> Data? {
        guard let file, let data = try? Data(contentsOf: file), EventNotifier.isPicture(data) else { return nil }
        return data
    }

    /// The delivered notifications that came from this record's own push.
    public static func identifiersToReplace(
        for recordName: String,
        in delivered: [(identifier: String, userInfo: [AnyHashable: Any])]
    ) -> [String] {
        delivered.filter { item in
            let push = CKNotification(fromRemoteNotificationDictionary: item.userInfo)
            return (push as? CKQueryNotification)?.recordID?.recordName == recordName
        }.map(\.identifier)
    }
}
