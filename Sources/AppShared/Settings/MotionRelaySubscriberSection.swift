#if os(iOS)
import SwiftUI

/// iOS Settings section gating the CloudKit motion-event subscriber.
/// Symmetric to the macOS-side `MotionRelayPublisherSection`. Added
/// in 0.6.0 — until now the toggle (`subscriberEnabled`, default ON)
/// was effectively invisible, leaving users with no surface to
/// confirm or change the relay reception state on iOS.
///
/// AGENTS.md §5 — the subscriber writes nothing externally; it only
/// receives CloudKit silent pushes through the user's own iCloud
/// account.
public struct MotionRelaySubscriberSection: View {
    /// `@AppStorage` requires a non-optional default; the actual default
    /// when the key is missing is read by `MotionEventRelaySettings`
    /// (also defaults to true) — the two are aligned.
    @AppStorage(MotionEventRelaySettings.subscriberEnabledKey)
    private var subscriberEnabled: Bool = true

    public init() {}

    public var body: some View {
        Section("Receive motion events from other Apple devices") {
            Toggle("Receive on this iPhone / iPad", isOn: $subscriberEnabled)
            Text("Apple's CloudKit silently delivers motion events from your Mac (or another Mac running Reolens with the relay publisher on) to this device. The setting takes effect on next app launch.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if !subscriberEnabled {
                Label("Subscription paused — motion notifications from other devices will not arrive.", systemImage: "bell.slash")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.orange)
            }
        }
    }
}
#endif
