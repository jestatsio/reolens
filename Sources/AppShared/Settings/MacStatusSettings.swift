import SwiftUI

/// Settings > Always-on Mac, on iPhone and iPad. They can't watch cameras all day,
/// so there is no switch to do that. The Mac shows `AlwaysOnMacSettings`.
struct MacStatusSettings: View {
    @MainActor static func status() -> GroupStatus? { nil }

    var body: some View {
        #if os(iOS)
        MotionRelaySubscriberSection()
        #endif
    }
}
