import SwiftUI

struct AwayStep: View {
    @Environment(AppHome.self) private var home

    var body: some View {
        SetupPage(
            "Away from Home",
            text: "Reolens connects straight to your cameras, so it needs a way into your home network when you're out. Tailscale is an app that does this.",
            next: SetupButton(title: "Done") { home.goOn(from: .away, home.facts()) }
        ) {
            Section {
                Link("Open the Guide", destination: URL(string: "https://reolens.io/remote-connectivity")!)
            }
        }
    }
}
