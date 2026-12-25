import SwiftUI
import ReolinkAPI

/// Settings > Cameras: every camera and hub, and a page for each.
struct CamerasSettings: View {
    /// One line of the list. Only a hub's cameras have a `channel`.
    struct Row: Hashable, Identifiable {
        /// Stays the same when the camera connects or gets another name. A new one
        /// would close the open page.
        struct ID: Hashable {
            let cameraID: UUID
            let channel: Int?
        }

        let id: ID
        let title: String
        var cameraID: UUID { id.cameraID }
        var channel: Int? { id.channel }

        init(cameraID: UUID, channel: Int? = nil, title: String) {
            id = ID(cameraID: cameraID, channel: channel)
            self.title = title
        }
    }

    @Environment(CameraStore.self) private var store

    static func status(store: CameraStore) -> GroupStatus? {
        guard !store.camerasAreMissing else { return nil }
        return status(store.orderedCameras().map { store.reach(of: $0.id) })
    }

    /// Nil while it isn't known: a camera connects when a screen needs it.
    nonisolated static func status(_ cameras: [CameraReach]) -> GroupStatus? {
        if cameras.isEmpty { return GroupStatus("None added") }
        let locked = cameras.count { $0 == .needsPassword }
        if locked > 0 {
            return GroupStatus(locked == 1 ? "1 needs a password" : "\(locked) need a password", needsAttention: true)
        }
        let online = cameras.map(\.onlineCount).reduce(0, +), offline = cameras.map(\.offlineCount).reduce(0, +)
        if offline > 0 { return GroupStatus("\(online) of \(online + offline) online", needsAttention: true) }
        if cameras.contains(.connecting) { return GroupStatus("Connecting") }
        return online == 0 ? nil : GroupStatus("\(online) online")
    }

    /// A single camera is one row. A hub is a row too, before those of its cameras.
    nonisolated static func rows(for entry: CameraEntry, channels: [ChannelStatus]) -> [Row] {
        guard channels.count > 1 else {
            return [Row(cameraID: entry.id, title: entry.displayName)]
        }
        return [Row(cameraID: entry.id, title: entry.displayName)]
            + channels.map { Row(cameraID: entry.id, channel: $0.channel, title: $0.title) }
    }

    /// Never the error's own words, because they can hold the camera's address.
    nonisolated static func message(for error: any Error, saving: Bool) -> String {
        let code = switch error {
        case let error as CGIError: error.rspCode
        case ReolinkClientError.commandFailed(_, let error): error.rspCode
        default: 0
        }
        if code == CGIErrorCode.notSupport.rawValue { return "This camera doesn't support this setting." }
        return saving
            ? "Couldn't save this on the camera. Check that it's online, then try again."
            : "Couldn't read this from the camera. Check that it's online, then try again."
    }

    var body: some View {
        if store.camerasAreMissing {
            Section { Text(UnreadableCameraListView.message) }
        } else if store.cameras.isEmpty {
            Section { Text("Add a camera in Live.") }
        }
        ForEach(store.orderedCameras()) { entry in
            let channels = store.session(for: entry.id)?.liveChannels ?? []
            Section {
                ForEach(Self.rows(for: entry, channels: channels)) { row in
                    NavigationLink {
                        CameraPage(row: row)
                    } label: {
                        LabeledContent(row.title, value: status(of: row, channels: channels))
                    }
                }
            }
        }
    }

    private func status(of row: Row, channels: [ChannelStatus]) -> String {
        guard let channel = channels.first(where: { $0.channel == row.channel }), channels.count > 1 else {
            return store.reach(of: row.cameraID).text
        }
        return channel.statusText
    }
}

/// One camera's settings. A hub, and a camera that isn't connected, have only the first section.
private struct CameraPage: View {
    let row: CamerasSettings.Row
    @Environment(CameraStore.self) private var store
    @State private var enteringPassword: CameraEntry?

    var body: some View {
        // Looked up each time, because Reconnect and a new password make a new session.
        let session = store.session(for: row.cameraID)
        Group {
            if let session, let channel = channel(in: session.liveChannels) {
                ChannelSettingsView(session: session, channel: channel)
            } else if store.cameras.contains(where: { $0.id == row.cameraID }) {
                if row.channel == nil {
                    Form { CameraSection(cameraID: row.cameraID, channel: nil) }
                        .formStyle(.grouped)
                } else {
                    // Not the hub's own section: its name and alerts are for all of its cameras.
                    ContentUnavailableView(
                        "Not Connected", systemImage: "video.slash",
                        description: Text("This camera's settings show up when its hub is connected.")
                    )
                }
            } else {
                ContentUnavailableView("Camera Removed", systemImage: "video.slash")
            }
        }
        .navigationTitle(row.title)
        .toolbarTitleDisplayMode(.inline)
        .task(id: session.map { ObjectIdentifier($0) }) { await session?.connect() }
        // Here, so that it stays open when the camera connects and the page changes.
        .environment(\.enteringPassword, $enteringPassword)
        .sheet(item: $enteringPassword) { EnterPasswordSheet(entry: $0) }
    }

    /// A single camera is its session's only one.
    private func channel(in channels: [ChannelStatus]) -> ChannelStatus? {
        row.channel == nil && channels.count == 1 ? channels[0] : channels.first { $0.channel == row.channel }
    }
}

private extension EnvironmentValues {
    /// Set where a view around the section shows the password sheet.
    @Entry var enteringPassword: Binding<CameraEntry?>?
}

/// The first section of a camera's page: its name, whether it works, and its alerts.
/// The password and the connection belong to the hub, so a hub's camera doesn't show them.
struct CameraSection: View {
    let cameraID: UUID
    /// Nil for a hub, and for a camera that isn't connected.
    let channel: ChannelStatus?

    @Environment(CameraStore.self) private var store
    @State private var muting = CameraNotificationPreferences.shared
    @State private var name = ""
    @State private var enteringPassword: CameraEntry?
    @Environment(\.enteringPassword) private var enteringPasswordOutside
    @FocusState private var isNaming: Bool

    var body: some View {
        if let entry = store.cameras.first(where: { $0.id == cameraID }) {
            let session = store.session(for: cameraID)
            let isOnHub = channel != nil && (session?.liveChannels.count ?? 0) > 1
            Section("Camera") {
                if isOnHub, let channel {
                    LabeledContent("Name", value: channel.title)
                    LabeledContent("Status", value: channel.statusText)
                } else {
                    // An iPhone form shows no label for a field by itself.
                    LabeledContent("Name") {
                        TextField("Name", text: $name)
                            .focused($isNaming)
                            .onSubmit(saveName)
                            .onChange(of: entry.displayName, initial: true) { _, saved in name = saved }
                            .onChange(of: isNaming) { if !isNaming { saveName() } }
                            // Closing the page doesn't always end the editing first.
                            .onDisappear(perform: saveName)
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Status", value: store.reach(of: cameraID).text)
                    Button(session == nil ? "Enter Password…" : "Change Password…") {
                        (enteringPasswordOutside ?? $enteringPassword).wrappedValue = entry
                    }
                    .sheet(item: $enteringPassword) { EnterPasswordSheet(entry: $0) }
                    if session != nil {
                        Button("Reconnect") { store.reconnect(cameraID) }
                    }
                }
                let alertsFor = isOnHub ? channel?.channel : nil
                Toggle("Alerts", isOn: Binding(
                    get: { muting.isNotificationsEnabled(for: cameraID, channel: alertsFor) },
                    set: { muting.setNotificationsEnabled($0, for: cameraID, channel: alertsFor) }
                ))
                // Muting the hub mutes all of its cameras.
                .disabled(isOnHub && !muting.isNotificationsEnabled(for: cameraID))
            }
        }
    }

    /// An empty name isn't saved, and the old one comes back.
    private func saveName() {
        guard let entry = store.cameras.first(where: { $0.id == cameraID }) else { return }
        let new = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if new.isEmpty {
            name = entry.displayName
        } else if new != entry.displayName {
            store.rename(cameraID, to: new)
        }
    }
}

extension ChannelStatus {
    var statusText: String { isAsleep ? "Asleep" : isOnline ? "Online" : "Offline" }
}
