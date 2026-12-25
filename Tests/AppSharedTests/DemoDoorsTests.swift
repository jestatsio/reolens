import Foundation
import Testing

/// The demo home is only safe while every screen reaches storage and cameras
/// through `CameraStore.places` and `CameraSession`. This reads the source, so
/// a new screen that goes around them fails here and not in front of a user.
@Suite("Screens reach storage and cameras only through the demo's doors")
struct DemoDoorsTests {
    /// What may be named only in these files. Before adding a file, check that
    /// the demo can't reach it, and say why at the end of its line.
    private static let doors: [String: Set<String>] = [
        "NotificationHistory.shared": [
            "HomePlaces.swift",
            "EventNotifier.swift",          // real alerts only
        ],
        "RecordingIndex.shared": ["HomePlaces.swift"],
        "RecordingsCache.shared": ["HomePlaces.swift"],
        "NLSearchHistory.shared": ["HomePlaces.swift"],
        "EventDescriptions.shared": [
            "ActivityView.swift",           // skips it in the demo
            "LateDescriptions.swift",       // fetched by the user's Activity and Recordings only
            "AllRecordingsView.swift", "ClipView.swift", "FollowView.swift", // skip it in the demo
            "DigestDetailView.swift",       // the user's own digest
            "DescriptionSwitch.swift",      // the user pressed the switch
            "EventSpotlight.swift",         // both apps give it the user's cameras only
        ],
        "LateDescriptions.shared": [
            "ActivityView.swift", "AllRecordingsView.swift", "RecordingsView.swift", // skip it in the demo
            "DescriptionSwitch.swift",      // the user pressed the switch
        ],
        "HubExpansionStore.shared": ["HomePlaces.swift"],
        "SystemKeychainItems()": ["Keychain.swift", "CameraKeychainStore.swift"],
        "StreamURLs(": [
            "CameraSession.swift", "CameraSession+Video.swift",
        ],
        "CameraSession(": [
            "CameraStore.swift",            // makes a sample one for the demo
            "CameraLoginCheck.swift",       // adding a camera and its password: not in the demo
        ],
        "LiveVideoPlayer(": ["CameraSession+Video.swift"],
        "CameraPreviewService.shared": [
            "CameraStore.swift", "LiveTile.swift",      // both skip it for a sample camera
            "CameraPreviewImage.swift",                 // LiveTile shows it for real cameras only
            "CameraPreviewPrefetcher.swift",            // started for the user's store at launch
            "ChannelSettingsView.swift",                // not shown for a sample camera
            "ClipPictureView.swift",                    // skips it in the demo
            "LastPictures.swift",                       // only reads, and only for ClipPictureView
            "CameraGridView.swift",                     // pull to refresh: a sample camera has no snapshot address
        ],
        "ClipPictures.shared": [
            "CameraStore.swift",                        // the cleanup, not in the demo
            "ClipPictureView.swift",                    // skips it in the demo
            "AllRecordingsView.swift", "RecordingsView.swift", // try again what is on screen: nothing in the demo
            "ActivityView.swift",                       // the same
            "ClipPlayback.swift", "FollowView.swift",    // only say that a clip plays
        ],
        "CameraNotificationPreferences.shared": [
            "CameraStore.swift",                        // skips it for a sample camera
            "PerCameraNotificationsSection.swift", "CamerasSettings.swift", "CameraIntents.swift", "LiveCameraAPI.swift", // the user's home
            "ClipView.swift",                           // skips it in the demo
        ],
        "BookmarkAutoDownloader.shared": [
            "BookmarkAutoDownloader.swift", "RecordingActions.swift", // only for a bookmark, and the demo has none
        ],
        "ThumbnailCache.shared": [
            "RecordingsPreviews.swift",                 // Xcode previews
            "AlertClips.swift",                         // only reads, and AlertPicture skips it in the demo
        ],
        "RecordingBookmarkStore.": [
            "BookmarkAutoDownloader.swift", "RecordingActions.swift", // hidden in the demo; ClipView knows its clips by the camera
        ],
    ]
    @Test("No other file names them", arguments: doors.keys.sorted())
    func onlyThroughTheDoors(name: String) throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/AppShared")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var found: Set<String> = []
        for case let file as URL in files where file.pathExtension == "swift" {
            let code = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").filter {
                !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//")
            }
            if code.contains(where: { $0.contains(name) }) { found.insert(file.lastPathComponent) }
        }
        #expect(!found.isEmpty, "\(name) was renamed. Update this list.")
        #expect(found.subtracting(Self.doors[name]!) == [])
    }
}
