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
            symbol: "photo.on.rectangle.angled", title: "New Recordings",
            text: "Every clip has a picture. Open one to see its details beside the video."),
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
    /// Apple Intelligence doesn't tell when it changes.
    @State private var checks = 0

    var body: some View {
        let _ = checks
        Section {
            ForEach(WhatsNew.items) { row($0) }
            descriptions
        }
        .onActive {
            checks += 1
            Task { await HubHealth.shared.refresh() }
        }
    }

    private func row(_ item: WhatsNew) -> some View {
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

    /// The one line that also says if it works here, and turns it on.
    @ViewBuilder
    private var descriptions: some View {
        let status = DescriptionStatus.current
        row(WhatsNew(
            symbol: "sparkles", title: "AI Descriptions (Beta)",
            text: status.reason ?? DescriptionStatus.explanation(hasICloud: DescriptionStatus.hasICloud)))
        if DescriptionSwitch.shared.isOn {
            Label("On", systemImage: "checkmark")
        } else if status.canChange {
            Button("Turn On") { Task { await DescriptionSwitch.shared.set(true) } }
                .accessibilityLabel("Turn On AI Descriptions")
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
