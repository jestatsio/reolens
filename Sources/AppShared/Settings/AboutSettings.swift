import SwiftUI

/// Shared legal URLs and trademark/non-affiliation notices shown across About
/// screens and Demo Home so every entry point stays consistent.
enum AppLegalLinks {
    static let privacyPolicyURL = URL(string: "https://reolens.io/privacy")!
    static let supportURL = URL(string: "https://reolens.io/support")!
    static let shortDisclaimer = "Reolens is an independent app and is not affiliated with Reolink."
    static let fullDisclaimer = "Reolens is made by J&E Stats and is not affiliated with, sponsored by, or endorsed by Reolink. Reolink is a trademark of its respective owner."
}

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
            Link("Privacy Policy", destination: AppLegalLinks.privacyPolicyURL)
            Link("Support", destination: AppLegalLinks.supportURL)
        }

        Section {
            Text("An independent app for your Reolink cameras. No account, no ads, no tracking.\n\n\(AppLegalLinks.fullDisclaimer)")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
