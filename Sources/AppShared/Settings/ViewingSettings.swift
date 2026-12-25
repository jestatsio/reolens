import SwiftUI

/// Settings > Viewing. Only iPhone and iPad have a cellular connection.
struct ViewingSettings: View {
    @Environment(CameraStore.self) private var store
    @AppStorage(GridPreviewSetting.liveGridDefaultsKey) private var livePreviews: Bool = false
    #if os(iOS)
    @AppStorage(BackgroundDownloadPreferences.allowCellularKey) private var allowCellular: Bool = false
    #endif

    var body: some View {
        @Bindable var store = store
        @Bindable var preferences = store.preferences
        Section("Live") {
            Toggle(isOn: $livePreviews) {
                Text("Live Previews")
                Text("Shows live video in the grid instead of stills. Uses more power.")
            }
            Toggle(isOn: $store.showCameraNameOnFeed) {
                Text("Show Camera Names")
                Text("Adds the name and what was detected on top of live video.")
            }
        }
        Section("Recordings") {
            Picker("Playback Quality", selection: $preferences.defaultRecordingQuality) {
                ForEach(RecordingQuality.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            #if os(iOS)
            Toggle(isOn: $allowCellular) {
                Text("Download on Cellular")
                Text("Saves bookmarked clips without Wi-Fi.")
            }
            .onChange(of: allowCellular) {
                // The downloader makes a new background session with this setting.
                NotificationCenter.default.post(name: BookmarkAutoDownloader.preferencesDidChange, object: nil)
            }
            #endif
        }
    }
}
