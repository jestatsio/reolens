import SwiftUI

/// Settings > Always-on Mac, on iPhone and iPad. They can't watch cameras all day, so
/// this shows how the Mac is doing. The Mac has the switch, in `AlwaysOnMacSettings`.
struct MacStatusSettings: View {
    @AppStorage(MotionEventRelaySettings.subscriberEnabledKey) private var receiving: Bool = true

    static func status() -> GroupStatus? {
        status(mac: HubHealth.shared.state, receiving: MotionEventRelaySettings.subscriberEnabled)
    }

    /// Nil while it isn't known.
    nonisolated static func status(mac: HubAvailability, receiving: Bool) -> GroupStatus? {
        switch mac {
        case .unknown: nil
        case .noHubEverConfigured: GroupStatus("Not set up")
        case .roleOff: GroupStatus("Off")
        case .offline: GroupStatus("Offline", needsAttention: true)
        case .online: GroupStatus(receiving ? "Working" : "Alerts off here")
        }
    }

    var body: some View {
        Section {
            Text(explanation)
        }
        .onActive { Task { await HubHealth.shared.refresh() } }
        Section {
            Toggle("Get alerts from your Mac", isOn: $receiving)
            #if os(iOS)
                .onChange(of: receiving) { Task { await MotionEventRelaySettings.applyReceiving() } }
            #endif
        }
    }

    private var explanation: String {
        switch HubHealth.shared.state {
        case .unknown:
            "Can't check your Mac right now."
        case .noHubEverConfigured:
            "On a Mac that stays on, open Reolens > Settings and turn on Always-on Mac. It watches your cameras and sends alerts here."
        case .roleOff(let name):
            "Always-on Mac is turned off on \(name)."
        case .offline(let name, let lastSeen):
            "\(name) was last seen \(lastSeen.formatted(.relative(presentation: .named))). Alerts are paused."
        case .online(let name):
            "\(name) is watching your cameras."
        }
    }
}
