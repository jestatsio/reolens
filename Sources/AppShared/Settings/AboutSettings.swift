import SwiftUI

/// Settings > About.
struct AboutSettings: View {
    static var version: String? { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String }

    var body: some View {
        Section {
            LabeledContent("Version", value: Self.version ?? "—")
            LabeledContent("Build", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—")
            Link("Project on GitHub", destination: URL(string: "https://github.com/jestatsio/reolens")!)
            Link("Report an issue", destination: URL(string: "https://github.com/jestatsio/reolens/issues")!)
        }

        Section {
            Text("Reolens is a native client for Reolink cameras and NVRs. Camera list and grid preferences sync via iCloud. Passwords stay on each device's Keychain by default — opt in to iCloud Keychain Sync in iCloud & Passwords to share them across your devices.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
