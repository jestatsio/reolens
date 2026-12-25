import Foundation

/// Where a home keeps what its screens show. The user's own home uses the
/// app's shared storage. The demo's is in memory, so nothing in it can reach
/// the user's cameras, alerts, or recordings.
@MainActor
public struct HomePlaces {
    var keychain: CameraKeychainStore
    let hubExpansion: HubExpansionStore
    let searches: NLSearchHistory
    public let alerts: NotificationHistory
    public let recordings: RecordingIndex
    /// The lists of clips that were loaded a moment ago.
    let recordingLists: RecordingsCache
    /// Nil in the user's own home.
    let sample: SampleCamera?

    public static let user = HomePlaces(
        keychain: CameraKeychainStore(),
        hubExpansion: HubExpansionStore.shared,
        searches: NLSearchHistory.shared,
        alerts: NotificationHistory.shared,
        recordings: RecordingIndex.shared,
        recordingLists: RecordingsCache.shared,
        sample: nil)

    static func inMemory(_ sample: SampleCamera, defaults: UserDefaults) -> HomePlaces {
        HomePlaces(
            keychain: CameraKeychainStore(items: MemoryKeychainItems(), defaults: defaults),
            hubExpansion: HubExpansionStore(kv: nil, defaults: defaults),
            searches: NLSearchHistory(defaults: defaults),
            alerts: NotificationHistory(storeURL: nil),
            recordings: RecordingIndex(storeURL: nil),
            recordingLists: RecordingsCache(),
            sample: sample)
    }
}
