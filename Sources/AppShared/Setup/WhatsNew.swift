import SwiftUI

/// One thing that is new in this version. Only what is in the app: each feature
/// adds its own line when it ships.
struct WhatsNew: Identifiable {
    let symbol: String
    let title: String
    let text: String

    var id: String { title }

    static let items = [
        WhatsNew(symbol: "bell", title: "Activity", text: "All your alerts in one place. Tap one to see its recording."),
        WhatsNew(
            symbol: "rectangle.grid.2x2", title: "The same app everywhere",
            text: "Live, Activity, Recordings and Settings work the same on iPhone, iPad and Mac."),
        WhatsNew(symbol: "gearshape", title: "Clearer Settings", text: "Each group says if it works, and what to do if it doesn't."),
        WhatsNew(symbol: "macwindow", title: "More on your Mac", text: "Widgets on the desktop."),
    ]
}

/// The lines, as a section of a form.
struct WhatsNewList: View {
    @ScaledMetric private var symbolWidth: CGFloat = 32

    var body: some View {
        Section {
            ForEach(WhatsNew.items) { item in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Image(systemName: item.symbol)
                        .font(.title2)
                        .foregroundStyle(.tint)
                        .frame(width: symbolWidth)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.headline)
                        Text(item.text).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Shown once after an update.
struct WhatsNewScreen: View {
    @Environment(AppHome.self) private var home

    static let title = "What's New in Reolens 0.11"

    var body: some View {
        SetupPage(
            Self.title, text: "Thanks for updating. This is what changed.",
            next: SetupButton(title: "Continue") { home.closeWhatsNew() }
        ) {
            WhatsNewList()
        }
    }
}
