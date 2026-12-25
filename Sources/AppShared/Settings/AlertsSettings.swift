import SwiftUI
import UserNotifications

/// Settings > Alerts. Only iPhone and iPad have a test alert here. On the Mac it's
/// in Always-on Mac, and goes to the other devices.
///
/// When Alerts is off, the other switches still work: an always-on Mac sends by
/// event type and camera, also when it shows no alerts itself.
struct AlertsSettings: View {
    @State private var notifier = EventNotifier.shared

    static func status(store: CameraStore) -> GroupStatus? {
        let cameras = store.orderedCameras()
        let muting = CameraNotificationPreferences.shared
        return status(
            enabled: EventNotifier.shared.enabled,
            permission: EventNotifier.shared.permissionStatus,
            anyEventType: EventNotifier.shared.hasEventTypeOn,
            allCamerasMuted: !cameras.isEmpty && cameras.allSatisfy { !muting.isNotificationsEnabled(for: $0.id) }
        )
    }

    nonisolated static func status(
        enabled: Bool, permission: UNAuthorizationStatus, anyEventType: Bool, allCamerasMuted: Bool
    ) -> GroupStatus {
        if !enabled { return GroupStatus("Off") }
        if permission == .denied { return GroupStatus("Blocked in system settings", needsAttention: true) }
        if permission == .notDetermined { return GroupStatus("Not allowed yet", needsAttention: true) }
        if !anyEventType { return GroupStatus("No event types on", needsAttention: true) }
        if allCamerasMuted { return GroupStatus("All cameras muted", needsAttention: true) }
        return GroupStatus("On")
    }

    var body: some View {
        permission
        Section {
            Toggle("Alerts", isOn: $notifier.enabled)
            #if os(iOS)
            TestAlertRows()
            #endif
        }
        .onActive { Task { await notifier.refreshPermissionStatus() } }
        NotificationCategoriesSection(notifier: notifier)
        PerCameraNotificationsSection()
        DailySummarySection()
    }

    /// Shown only when the system doesn't let alerts through.
    @ViewBuilder
    private var permission: some View {
        switch notifier.permissionStatus {
        case .denied:
            Section {
                Label("Alerts are blocked in system settings.", systemImage: "exclamationmark.triangle.fill")
                Button("Open System Settings") { notifier.openSystemSettings() }
            }
        case .notDetermined:
            Section {
                Label("Reolens needs your permission to show alerts.", systemImage: "exclamationmark.triangle.fill")
                Button("Allow Alerts") { Task { await notifier.requestPermission() } }
            }
        default:
            EmptyView()
        }
    }
}

#if os(iOS)
/// A button, and under it what came of it.
private struct TestAlertRows: View {
    @State private var sendingTest: Bool = false
    @State private var testFeedback: String?

    var body: some View {
        Button {
            Task { await postTestLocalNotification() }
        } label: {
            if sendingTest {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Sending…")
                }
            } else {
                Label("Send a Test Alert", systemImage: "paperplane")
            }
        }
        .disabled(sendingTest)

        if let testFeedback {
            Text(testFeedback)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// Shows an alert on this device, without a camera or a Mac.
    private func postTestLocalNotification() async {
        sendingTest = true
        defer { sendingTest = false }

        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional
                || settings.authorizationStatus == .ephemeral else {
            testFeedback = "Reolens isn't allowed to show alerts on this device."
            return
        }

        let content = UNMutableNotificationContent()
        content.title = "Test alert"
        content.body = "Alerts from Reolens look like this."
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "reolens.diagnostics.test.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        do {
            try await center.add(request)
            testFeedback = "Sent. If you don't see it, open the Settings app and look at Notifications for Reolens."
        } catch {
            testFeedback = "Couldn't send the test alert. Try again."
        }
    }
}
#endif

private struct DailySummarySection: View {
    @State private var enabled: Bool = OvernightDigestSettings.enabled
    @State private var hour: Int = OvernightDigestSettings.hourOfDay
    @State private var showingLast: Bool = false

    var body: some View {
        Section("Daily Summary") {
            Toggle("Daily Summary", isOn: $enabled)
                .onChange(of: enabled) { _, value in
                    OvernightDigestSettings.setEnabled(value)
                    Task { await DigestScheduler.shared.reconcileSchedule() }
                }
            Picker("Time", selection: $hour) {
                ForEach(0..<24, id: \.self) { Text(Self.name(ofHour: $0)).tag($0) }
            }
            .pickerStyle(.menu)
            .disabled(!enabled)
            .onChange(of: hour) { _, value in
                OvernightDigestSettings.setHourOfDay(value)
                Task { await DigestScheduler.shared.reconcileSchedule() }
            }
            Button("Show Last Summary") { showingLast = true }
                .sheet(isPresented: $showingLast) { DigestDetailView() }
            Button("Make One Now") { Task { await DigestScheduler.shared.runDigest() } }
        }
    }

    /// "7:00 AM" or "07:00", as set on the device.
    private static func name(ofHour hour: Int) -> String {
        // A fixed day without a clock change, so that every hour exists.
        let day = DateComponents(year: 2026, month: 1, day: 15, hour: hour)
        return Calendar.current.date(from: day)?.formatted(date: .omitted, time: .shortened) ?? "\(hour):00"
    }
}
