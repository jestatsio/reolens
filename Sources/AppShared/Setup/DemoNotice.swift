import SwiftUI

extension EnvironmentValues {
    /// Closes the demo and opens setup. The app sets it.
    @Entry var leaveDemoAndSetUp: @MainActor () -> Void = {}
}

/// In place of what a demo can't have, such as a camera's settings.
struct DemoNotice: View {
    private let text: String
    /// Whether it needs a button of its own to leave, as in a sheet.
    private let showsCancel: Bool

    @Environment(\.leaveDemoAndSetUp) private var leaveDemoAndSetUp
    @Environment(\.dismiss) private var dismiss

    init(_ text: String, showsCancel: Bool = false) {
        self.text = text
        self.showsCancel = showsCancel
    }

    var body: some View {
        ContentUnavailableView {
            Label("This Is a Demo", systemImage: "play.rectangle.on.rectangle")
        } description: {
            Text(text)
        } actions: {
            Button("Set Up Reolens") {
                if showsCancel { dismiss() }
                leaveDemoAndSetUp()
            }
            .buttonStyle(.borderedProminent)
            if showsCancel {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
    }
}
