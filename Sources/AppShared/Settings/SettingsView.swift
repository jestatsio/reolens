#if os(iOS)
import SwiftUI

/// Settings on iPhone and iPad: one page with every group. Goes inside a
/// `NavigationStack`.
///
/// Not on the Mac, which has a Settings window with its own `SettingsView`,
/// made of the same groups and those that only a Mac has.
public struct SettingsView: View {
    @State private var showingDiagnostics = false

    public init() {}

    public var body: some View {
        Form {
            SettingsCamerasBucket()
            SettingsNotificationsBucket()
            SettingsDisplayBucket()
            SettingsBackgroundBucket()
            SettingsPrivacyBucket()
            SettingsAdvancedBucket(showingDiagnostics: $showingDiagnostics)
            SettingsAboutBucket()
        }
        .navigationTitle("Settings")
    }
}
#endif
