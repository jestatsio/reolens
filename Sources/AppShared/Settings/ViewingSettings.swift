import SwiftUI

/// Settings > Viewing. Only iPhone and iPad have a cellular connection.
struct ViewingSettings: View {
    @Environment(CameraStore.self) private var store
    @AppStorage(GridPreviewSetting.liveGridDefaultsKey) private var liveGridEnabled: Bool = false

    var body: some View {
        @Bindable var store = store
        Section("Display") {
            Toggle("Show camera name on live feed", isOn: $store.showCameraNameOnFeed)
            Text("Reolink cameras burn their own date / time / name overlay into the top of the frame, so by default Reolens hides its own camera-name badge. Turn this on if your cameras have OSD off and you want the label back.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        Section("Grid previews") {
            Toggle("Live previews in grid", isOn: $liveGridEnabled)
            Text("By default, the multi-camera grid shows the last snapshot from each camera and only streams live when you open a single camera — friendlier on battery and bandwidth. Turn this on to bring back continuous live grids.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        DefaultRecordingQualitySection(preferences: store.preferences)
        #if os(iOS)
        BackgroundDownloadsSection()
        #endif
    }
}

/// 0.7.0 — Default playback quality picker. Lives in its own small
/// view so the `@Bindable` for `AppPreferences` (which is `@Observable`
/// in its own right) can drive the Picker selection through SwiftUI's
/// projected-binding sugar without needing a passthrough on
/// `CameraStore`.
private struct DefaultRecordingQualitySection: View {
    @Bindable var preferences: AppPreferences

    var body: some View {
        Section("Recordings playback") {
            Picker("Default quality", selection: $preferences.defaultRecordingQuality) {
                ForEach(RecordingQuality.allCases, id: \.self) { quality in
                    Text(quality.longLabel).tag(quality)
                }
            }
            Text("Quality used when you play a recording. You can still switch in the player. Low (sub stream) starts dramatically faster; High (main stream) is full resolution.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
