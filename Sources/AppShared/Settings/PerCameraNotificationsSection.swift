import SwiftUI
import ReolinkAPI

/// Settings > Alerts > Cameras: a switch for each camera. A hub opens to show its
/// cameras, and its own switch mutes them all. The switches sync between devices.
public struct PerCameraNotificationsSection: View {
    @Environment(CameraStore.self) private var store
    @State private var prefs = CameraNotificationPreferences.shared

    public init() {}

    public var body: some View {
        Section {
            if store.cameras.isEmpty {
                Text(store.camerasAreMissing
                    ? UnreadableCameraListView.message
                    : "Add a camera in Live.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.orderedCameras()) { entry in
                    cameraRow(for: entry)
                }
            }
        } header: {
            Text("Cameras")
        } footer: {
            if !store.cameras.isEmpty {
                Text("Turning a camera off here turns it off on all your devices.")
            }
        }
    }

    @ViewBuilder
    private func cameraRow(for entry: CameraEntry) -> some View {
        // Use `liveChannels` so a 32-channel DVR with 6 cameras
        // paired only shows the 6 real cameras here — same filter
        // the main camera list uses (`CameraSession.liveChannels`
        // drops slots with no name AND no typeInfo).
        let channels = store.session(for: entry.id)?.liveChannels ?? []
        if channels.count > 1 {
            hubRow(for: entry, channels: channels)
        } else {
            deviceToggleRow(for: entry)
        }
    }

    /// Single-camera device — same flat toggle as before.
    @ViewBuilder
    private func deviceToggleRow(for entry: CameraEntry) -> some View {
        Toggle(entry.displayName, isOn: Binding(
            get: { prefs.isNotificationsEnabled(for: entry.id) },
            set: { prefs.setNotificationsEnabled($0, for: entry.id) }
        ))
    }

    /// Multi-channel hub — a disclosure group with the hub-level
    /// toggle on top and one toggle per nested camera. When the hub
    /// is muted, the child rows are disabled (their state is preserved
    /// but the device-level mute supersedes them, so showing them as
    /// "on" would be misleading).
    @ViewBuilder
    private func hubRow(for entry: CameraEntry, channels: [ChannelStatus]) -> some View {
        let deviceEnabled = prefs.isNotificationsEnabled(for: entry.id)
        DisclosureGroup {
            ForEach(channels) { ch in
                Toggle(isOn: Binding(
                    get: { prefs.isNotificationsEnabled(for: entry.id, channel: ch.channel) },
                    set: { prefs.setNotificationsEnabled($0, for: entry.id, channel: ch.channel) }
                )) {
                    Text(channelLabel(for: ch))
                }
                .disabled(!deviceEnabled)
            }
        } label: {
            Toggle(isOn: Binding(
                get: { deviceEnabled },
                set: { prefs.setNotificationsEnabled($0, for: entry.id) }
            )) {
                Text(entry.displayName)
                if let muted = mutedText(entry: entry, channels: channels, deviceEnabled: deviceEnabled) {
                    Text(muted)
                }
            }
        }
    }

    private func channelLabel(for ch: ChannelStatus) -> String {
        let trimmed = (ch.name ?? "").trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            return "Camera \(ch.channel + 1)"
        }
        return trimmed
    }

    /// How many of the hub's cameras are muted, so that it shows without opening the hub.
    private func mutedText(entry: CameraEntry, channels: [ChannelStatus], deviceEnabled: Bool) -> String? {
        let muted = channels.count { !prefs.isNotificationsEnabled(for: entry.id, channel: $0.channel) }
        if !deviceEnabled || muted == channels.count { return "All muted" }
        return muted == 0 ? nil : "\(muted) of \(channels.count) muted"
    }
}
