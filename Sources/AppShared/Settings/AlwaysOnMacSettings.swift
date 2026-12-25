#if os(macOS)
import ServiceManagement
import SwiftUI

/// Settings > Always-on Mac, on the Mac. iPhone and iPad can't watch cameras all day
/// and show `MacStatusSettings`.
struct AlwaysOnMacSettings: View {
    @Environment(CameraStore.self) private var store
    @Environment(AlwaysOnMacSwitch.self) private var alwaysOn: AlwaysOnMacSwitch?
    @State private var enteringPassword: CameraEntry?

    static func status(store: CameraStore, alwaysOn: AlwaysOnMacSwitch?, iCloud: ICloudState) -> GroupStatus? {
        guard let alwaysOn else { return nil }
        if store.camerasAreMissing, alwaysOn.setup == .on {
            return GroupStatus("Can't read your cameras", needsAttention: true)
        }
        return status(
            setup: alwaysOn.setup, iCloud: iCloud, anyEventType: EventNotifier.shared.hasEventTypeOn,
            allCamerasMuted: store.allCamerasMuted,
            cameras: store.orderedCameras().map { store.reach(of: $0.id) }, loginItem: alwaysOn.loginItem
        )
    }

    /// Says "Working" only when alerts can go out.
    nonisolated static func status(
        setup: SetupState, iCloud: ICloudState, anyEventType: Bool, allCamerasMuted: Bool, cameras: [CameraReach],
        loginItem: AlwaysOnMacSwitch.LoginItem
    ) -> GroupStatus {
        func problem(_ text: String) -> GroupStatus { GroupStatus(text, needsAttention: true) }
        switch setup {
        case .off: return GroupStatus("Off")
        case .partial: return problem("Partly set up")
        case .on: break
        }
        switch iCloud {
        case .unavailable: return problem("iCloud isn't available")
        case .accountChanged: return problem("iCloud account changed")
        case .ready: break
        }
        if !anyEventType { return problem("No event types on") }
        if cameras.isEmpty { return problem("No cameras") }
        if allCamerasMuted { return problem("All cameras muted") }
        let locked = cameras.count { $0 == .needsPassword }
        if locked > 0 { return problem(locked == 1 ? "1 camera needs a password" : "\(locked) cameras need a password") }
        let offline = cameras.map(\.offlineCount).reduce(0, +)
        if offline > 0 { return problem(offline == 1 ? "1 camera is offline" : "\(offline) cameras are offline") }
        if loginItem == .needsApproval { return problem("Can't start at login") }
        return GroupStatus(cameras.contains(.connecting) || cameras.contains(.notConnected) ? "Connecting" : "Working")
    }

    var body: some View {
        ICloudAccountNotice()
        if let alwaysOn {
            AlwaysOnMacSwitchSection(alwaysOn: alwaysOn)
            if !alwaysOn.missing.contains(.watch) { cameras }
            if !alwaysOn.missing.contains(.relay) { TestAlertSection() }
        }
    }

    private var cameras: some View {
        Section {
            if store.camerasAreMissing {
                Text(UnreadableCameraListView.message)
            } else if store.cameras.isEmpty {
                Text("Add a camera in Live.")
            }
            ForEach(store.orderedCameras()) { entry in
                let reach = store.reach(of: entry.id)
                LabeledContent(entry.displayName) {
                    if reach == .needsPassword {
                        Text("Needs a password")
                        Button("Enter Password…") { enteringPassword = entry }
                            .accessibilityLabel("Enter Password for \(entry.displayName)")
                    } else {
                        Text(reach.text)
                    }
                }
            }
        } header: {
            Text("Cameras Watched")
        }
        .sheet(item: $enteringPassword) { EnterPasswordSheet(entry: $0) }
    }
}

/// The switch, and what the system says about starting at login. Also a step of the wizard.
struct AlwaysOnMacSwitchSection: View {
    let alwaysOn: AlwaysOnMacSwitch

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { alwaysOn.setup != .off }, set: { alwaysOn.set($0) })) {
                Text("Always-on Mac")
                Text("Watches your cameras, sends alerts to your other devices, stays in the menu bar and starts at login.")
            }
            if alwaysOn.setup == .partial {
                LabeledContent {
                    Button("Finish") { alwaysOn.set(true) }
                } label: {
                    Text("Not on yet: \(alwaysOn.missing.map(\.title).formatted(.list(type: .and))).")
                }
            }
            if let problem = loginProblem {
                LabeledContent {
                    Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                } label: {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                }
            }
        }
    }

    private var loginProblem: String? {
        if alwaysOn.loginRefused {
            return alwaysOn.loginItem == .off
                ? "Your Mac didn't allow Reolens to start at login. Everything else is on."
                : "Your Mac didn't remove Reolens from Login Items. Remove it there."
        }
        return alwaysOn.loginItem == .needsApproval ? "Allow Reolens in Login Items, so it starts with your Mac." : nil
    }
}

private struct TestAlertSection: View {
    @State private var sending = false
    @State private var result: String?

    var body: some View {
        Section {
            Button {
                Task { await send() }
            } label: {
                if sending {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Sending…")
                    }
                } else {
                    Text("Send a Test Alert to Other Devices")
                }
            }
            .disabled(sending)
            if let result {
                Text(result).foregroundStyle(.secondary)
            }
        } header: {
            Text("Alerts Sent")
        } footer: {
            Text("The event types and cameras you turn on in Alerts decide what is sent.")
        }
    }

    /// Sends an event the same way as a real one, so it tests everything up to the
    /// alert on the other device. "test" gives it a title of its own there.
    private func send() async {
        sending = true
        defer { sending = false }
        // A new ID each time, because the number of events per camera is limited.
        await CloudKitMotionEventPublisher().publish(MotionEvent(
            cameraID: UUID(), channel: 0, detection: "test", timestamp: Date(), cameraName: "Relay test"
        ))
        let sent = await RelayDiagnostics.shared.snapshot().lastPublisherSaveSucceeded == true
        result = sent
            ? "Sent. It should arrive on your iPhone or iPad within 30 seconds."
            : "Couldn't send it. Push Diagnostics in Advanced says why."
    }
}
#endif
