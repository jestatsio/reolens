import SwiftUI

/// Above every screen of the demo, so that nobody takes it for their own home.
struct DemoBar: View {
    @Environment(AppHome.self) private var home

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                text
                Spacer(minLength: 12)
                leave
            }
            VStack(alignment: .leading, spacing: 6) {
                text
                leave
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // It is on every screen, and must leave room for it.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilitySortPriority(1)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Demo Home").font(.headline)
            Text("These cameras aren't real.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var leave: some View {
        Button("Leave Demo") { home.leaveDemo() }
            .buttonStyle(.bordered)
    }
}
