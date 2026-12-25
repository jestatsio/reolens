import SwiftUI

/// Settings > About.
struct AboutSettings: View {
    static var version: String? { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String }

    @Environment(AppHome.self) private var home: AppHome?

    var body: some View {
        if let home {
            Section {
                NavigationLink("What's New") {
                    Form { WhatsNewList() }
                        .formStyle(.grouped)
                        .navigationTitle(WhatsNewScreen.title)
                        .toolbarTitleDisplayMode(.inline)
                }
                Button("Run Setup Again") {
                    home.runSetupAgain()
                    home.showMainWindow()
                }
            }
        }
        Section {
            LabeledContent("Version", value: Self.version ?? "—")
            LabeledContent("Build", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—")
            Link("Project on GitHub", destination: URL(string: "https://github.com/jestatsio/reolens")!)
            Link("Report an Issue", destination: URL(string: "https://github.com/jestatsio/reolens/issues")!)
            Link("Privacy Policy", destination: URL(string: "https://reolens.io/privacy")!)
        }

        Section {
            Text("Watch your own Reolink cameras. No account, no ads, no tracking.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
