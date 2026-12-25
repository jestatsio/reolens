import SwiftUI

/// Settings > About.
struct AboutSettings: View {
    static var version: String? { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String }

    var body: some View {
        Section {
            LabeledContent("Version", value: Self.version ?? "—")
            LabeledContent("Build", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—")
            Link("Project on GitHub", destination: URL(string: "https://github.com/jestatsio/reolens")!)
            Link("Report an Issue", destination: URL(string: "https://github.com/jestatsio/reolens/issues")!)
        }

        Section {
            Text("Watch your own Reolink cameras. No account, no ads, no tracking.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
