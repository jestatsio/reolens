import SwiftUI

/// Settings > AI Descriptions.
struct AIDescriptionsSettings: View {
    @MainActor
    static func status() -> GroupStatus {
        let status = DescriptionStatus.current
        return GroupStatus(status.summary, needsAttention: DescriptionSwitch.shared.isOn && status.reason != nil)
    }

    var body: some View { AIDescriptionsSection() }
}

/// The switch, and whether it works. Also part of the wizard's Alerts step.
struct AIDescriptionsSection: View {
    @State private var confirmsOff = false
    /// Apple Intelligence doesn't tell when it changes.
    @State private var checks = 0

    private let descriptions = DescriptionSwitch.shared

    var body: some View {
        _ = checks
        let status = DescriptionStatus.current
        let hasICloud = DescriptionStatus.hasICloud
        return Section {
            Toggle(isOn: Binding(get: { descriptions.isOn }, set: { on in
                if on {
                    Task { await descriptions.set(true) }
                } else {
                    confirmsOff = true
                }
            })) {
                Text("AI Descriptions \(Text("Beta").font(.caption).foregroundStyle(.secondary))")
                Text(DescriptionStatus.explanation(hasICloud: hasICloud))
            }
            .disabled(!status.canChange)
            .accessibilityIdentifier("ai-descriptions")
            .alert("Turn off AI Descriptions?", isPresented: $confirmsOff) {
                Button("Turn Off", role: .destructive) { Task { await descriptions.set(false) } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(hasICloud
                    ? "This turns it off on all your devices and deletes the saved descriptions."
                    : "This deletes the saved descriptions.")
            }
            if let reason = status.reason { Text(reason) }
            if let writer = status.writer { Text(writer).foregroundStyle(.secondary) }
        } footer: {
            Text("Beta. Descriptions can be wrong. Pictures are read on your own devices. You can also search for descriptions in Spotlight.")
        }
        .onActive {
            checks += 1
            Task { await HubHealth.shared.refresh() }
        }
    }
}
