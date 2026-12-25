import Foundation
import Testing
import UserNotifications
@testable import AppShared

@Suite("Alerts status") struct AlertsSettingsTests {
    private func status(
        _ enabled: Bool = true, _ permission: UNAuthorizationStatus = .authorized, types: Bool = true, muted: Bool = false
    ) -> GroupStatus {
        AlertsSettings.status(enabled: enabled, permission: permission, anyEventType: types, allCamerasMuted: muted)
    }
    @Test("On, or off by choice") func onOrOff() {
        #expect(status() == GroupStatus("On"))
        #expect(status(true, .provisional) == GroupStatus("On"))
        #expect(status(false, .denied, types: false, muted: true) == GroupStatus("Off"))
    }
    @Test("Names the first thing that blocks alerts") func blocked() {
        func blocked(_ text: String) -> GroupStatus { GroupStatus(text, needsAttention: true) }
        #expect(status(true, .denied, types: false, muted: true) == blocked("Blocked in system settings"))
        #expect(status(true, .notDetermined) == blocked("Not allowed yet"))
        #expect(status(types: false, muted: true) == blocked("No event types on"))
        #expect(status(muted: true) == blocked("All cameras muted"))
    }
}
