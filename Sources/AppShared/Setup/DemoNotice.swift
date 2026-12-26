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
    /// Whether to include read-only privacy, support, and non-affiliation links.
    private let showsAbout: Bool

    @Environment(\.leaveDemoAndSetUp) private var leaveDemoAndSetUp
    @Environment(\.dismiss) private var dismiss

    init(_ text: String, showsCancel: Bool = false, showsAbout: Bool = false) {
        self.text = text
        self.showsCancel = showsCancel
        self.showsAbout = showsAbout
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                unavailableView
                Spacer(minLength: 0)
                if showsAbout {
                    aboutFooter
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            ScrollView {
                VStack(spacing: 16) {
                    unavailableView
                    if showsAbout {
                        aboutFooter
                    }
                }
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var unavailableView: some View {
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
        .fixedSize(horizontal: false, vertical: true)
    }

    private var aboutFooter: some View {
        VStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) {
                    privacyLink
                    supportLink
                }
                VStack(spacing: 4) {
                    privacyLink
                    supportLink
                }
            }
            Text(AppLegalLinks.shortDisclaimer)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }

    private var privacyLink: some View {
        Link(destination: AppLegalLinks.privacyPolicyURL) {
            Text("Privacy Policy")
                .font(.footnote)
                .frame(minHeight: 44)
                .contentShape(.rect)
        }
    }

    private var supportLink: some View {
        Link(destination: AppLegalLinks.supportURL) {
            Text("Support")
                .font(.footnote)
                .frame(minHeight: 44)
                .contentShape(.rect)
        }
    }
}
