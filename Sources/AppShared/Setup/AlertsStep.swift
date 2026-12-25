import SwiftUI
import UserNotifications

/// Explains alerts before the system asks about them. Only its button brings up
/// that question.
struct AlertsStep: View {
    @Environment(AppHome.self) private var home
    @Environment(AlwaysOnMacSwitch.self) private var alwaysOn: AlwaysOnMacSwitch?
    @State private var notifier = EventNotifier.shared
    /// Turned off in Settings before, so the event types alone would do nothing.
    @State private var wasOff = false

    var body: some View {
        page
            .onAppear { wasOff = !notifier.enabled }
            // Also after a visit to the system's settings.
            .onActive { Task { await notifier.refreshPermissionStatus() } }
            // Whether there is an always-on Mac decides the next step.
            .task { await HubHealth.shared.refresh() }
    }

    @ViewBuilder
    private var page: some View {
        switch notifier.permissionStatus {
        case .notDetermined:
            SetupPage(
                "Alerts", text: "Reolens can tell you when a camera sees a person, a vehicle or an animal.",
                next: SetupButton(title: "Allow Alerts") { Task { await notifier.requestPermission() } },
                skip: SetupButton(title: "Skip", action: goOn)
            ) {}
        case .denied:
            SetupPage(
                "Alerts", text: "Alerts are off in the system's settings.",
                next: SetupButton(title: "Continue", action: goOn)
            ) {
                Section {
                    Button("Open System Settings") { notifier.openSystemSettings() }
                }
            }
        default:
            SetupPage(
                "Alerts", text: "Choose what to be told about.",
                next: SetupButton(title: "Continue", action: goOn)
            ) {
                if wasOff {
                    Section { Toggle("Alerts", isOn: $notifier.enabled) }
                }
                NotificationCategoriesSection(notifier: notifier)
                if DescriptionStatus.current.canChange { AIDescriptionsSection() }
            }
        }
    }

    private func goOn() { home.goOn(from: .alerts, home.facts(alwaysOn: alwaysOn)) }
}
