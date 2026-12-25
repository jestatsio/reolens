import SwiftUI

struct SetupButton {
    let title: String
    var isEnabled = true
    let action: () -> Void
}

/// One page of the wizard, and What's New: a title, a text, what there is to do,
/// and at the bottom the button that goes on.
///
/// `content` is one or more sections of a form.
///
/// Platform difference: the color behind the form, which only the system's own
/// form has by itself.
struct SetupPage<Content: View>: View {
    private let title: String
    private let text: String
    private let next: SetupButton
    private let other: SetupButton?
    private let skip: SetupButton?
    private let content: Content

    @AccessibilityFocusState private var titleHasFocus: Bool

    init(
        _ title: String, text: String, next: SetupButton, other: SetupButton? = nil, skip: SetupButton? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.text = text
        self.next = next
        self.other = other
        self.skip = skip
        self.content = content()
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(title)
                        .font(.largeTitle.bold())
                        // Long titles are cut off otherwise.
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityFocused($titleHasFocus)
                    Text(text)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowBackground(Color.clear)
            }
            content
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: Self.width)
        .frame(maxWidth: .infinity)
        .safeAreaInset(edge: .bottom) { buttons }
        .background(background)
        .task {
            // The Mac doesn't move the focus to a new page by itself. Before the
            // page is on screen, there is nothing to focus.
            try? await Task.sleep(for: .milliseconds(500))
            titleHasFocus = true
        }
    }

    private static var width: CGFloat { 560 }

    private var background: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemGroupedBackground)
        #endif
    }

    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                button(skip)
                Spacer(minLength: 0)
                button(other)
                nextButton
            }
            VStack(spacing: 8) {
                nextButton
                button(other)
                button(skip)
            }
        }
        // The text above needs room, too.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .controlSize(.large)
        .padding()
        .frame(maxWidth: Self.width)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private var nextButton: some View {
        Button(next.title, action: next.action)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!next.isEnabled)
            // First, also where Skip stands before it.
            .accessibilitySortPriority(1)
    }

    @ViewBuilder
    private func button(_ button: SetupButton?) -> some View {
        if let button {
            Button(button.title, action: button.action)
                .disabled(!button.isEnabled)
        }
    }
}
