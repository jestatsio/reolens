import SwiftUI
import UserNotifications

/// Settings > Alerts. Only iPhone and iPad have a test alert here. On the Mac it's
/// in Always-on Mac, and goes to the other devices.
struct AlertsSettings: View {
    @State private var notifier = EventNotifier.shared

    @MainActor static func status(store: CameraStore) -> GroupStatus? { nil }

    var body: some View {
        Section("Notifications") {
            Toggle("Enable notifications", isOn: $notifier.enabled)
            Text("Post a notification with a snapshot whenever the hub reports motion or AI events on one of your cameras.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        // "Event types" — per-category toggles (Motion, Person,
        // Vehicle, Pet, …). 0.8.2 replaced the old AI-master + Motion
        // toggle pair with this single independent-category list.
        NotificationCategoriesSection(notifier: notifier)
        PerCameraNotificationsSection()
        OvernightDigestSettingsSection()

        Section("System permission") {
            NotificationPermissionRow(notifier: notifier)
        }
        .onActive { Task { await notifier.refreshPermissionStatus() } }
        #if os(iOS)
        TestAlertSection()
        #endif
    }
}

#if os(iOS)
private struct TestAlertSection: View {
    @State private var sendingTest: Bool = false
    @State private var testFeedback: String?

    var body: some View {
        Section {
            Button {
                Task { await postTestLocalNotification() }
            } label: {
                if sendingTest {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Sending…")
                    }
                } else {
                    Label("Send test notification on this device", systemImage: "paperplane")
                }
            }
            .disabled(sendingTest)

            if let testFeedback {
                Text(testFeedback)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Posts a local `UNUserNotificationCenter` notification immediately.
    /// Verifies the post-delivery half of the pipeline (system permission,
    /// notification center, sound + badge) without needing a publisher
    /// device or a real camera event.
    private func postTestLocalNotification() async {
        sendingTest = true
        defer { sendingTest = false }

        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional
                || settings.authorizationStatus == .ephemeral else {
            testFeedback = "System permission for notifications isn't granted on this device."
            return
        }

        let content = UNMutableNotificationContent()
        content.title = "Reolens test notification"
        content.body = "\(Pointer.tap) this to confirm push delivery works on this device."
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "reolens.diagnostics.test.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        do {
            try await center.add(request)
            testFeedback = "Test notification posted. If it doesn't appear in Notification Center, check iOS Settings → Reolens → Notifications."
        } catch {
            testFeedback = "Failed to post test notification: \(error.localizedDescription)"
        }
    }
}
#endif

struct NotificationPermissionRow: View {
    let notifier: EventNotifier

    var body: some View {
        switch notifier.permissionStatus {
        case .authorized, .provisional, .ephemeral:
            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                Text("Granted").foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        case .denied:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "xmark.seal.fill").foregroundStyle(.red)
                    Text("Denied — re-enable in System Settings.")
                        .foregroundStyle(.secondary)
                }
                Button("Open Notification Settings") {
                    notifier.openSystemSettings()
                }
                #if os(macOS)
                .controlSize(.small)
                #endif
            }
        case .notDetermined:
            VStack(alignment: .leading, spacing: 8) {
                Text("Permission not requested yet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Request permission") {
                    Task { await notifier.requestPermission() }
                }
                #if os(macOS)
                .controlSize(.small)
                #endif
            }
        @unknown default:
            Text(String(describing: notifier.permissionStatus))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

struct OvernightDigestSettingsSection: View {
    @State private var enabled: Bool = OvernightDigestSettings.enabled
    @State private var hour: Int = OvernightDigestSettings.hourOfDay
    @State private var showingPreview: Bool = false

    var body: some View {
        Section("Overnight digest") {
            Toggle("Daily summary notification", isOn: $enabled)
                .onChange(of: enabled) { _, value in
                    OvernightDigestSettings.setEnabled(value)
                    Task { await DigestScheduler.shared.reconcileSchedule() }
                }
            Picker("Time of day", selection: $hour) {
                ForEach(0..<24, id: \.self) { h in
                    Text(String(format: "%02d:00", h)).tag(h)
                }
            }
            #if os(iOS)
            .pickerStyle(.menu)
            #endif
            .disabled(!enabled)
            .onChange(of: hour) { _, value in
                OvernightDigestSettings.setHourOfDay(value)
                Task { await DigestScheduler.shared.reconcileSchedule() }
            }
            Text("Bundles last night's motion events into a single notification at the configured time. Default 07:00 local.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Preview last digest…") { showingPreview = true }
                .sheet(isPresented: $showingPreview) {
                    DigestDetailView()
                }
            Button("Build a digest now") {
                Task { await DigestScheduler.shared.runDigest() }
            }
            #if os(macOS)
            .help("Useful for verifying the pipeline without waiting for the scheduled time.")
            #endif
        }
    }
}
