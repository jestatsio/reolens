import SwiftUI

/// Platform difference: only a Mac can watch the cameras all day, so only it has
/// the switch. iPhone and iPad say where to find it.
struct AlwaysOnMacStep: View {
    @Environment(AppHome.self) private var home
    @Environment(AlwaysOnMacSwitch.self) private var alwaysOn: AlwaysOnMacSwitch?

    var body: some View {
        SetupPage(
            "Always-on Mac", text: Self.text,
            next: SetupButton(title: "Continue") {
                home.goOn(from: .alwaysOnMac, home.facts(alwaysOn: alwaysOn))
            }
        ) {
            #if os(macOS)
            if let alwaysOn {
                AlwaysOnMacSwitchSection(alwaysOn: alwaysOn)
                    // The user can change the login item in System Settings.
                    .onActive { alwaysOn.refresh() }
            }
            #endif
        }
    }

    private static var text: String {
        #if os(macOS)
        "A Mac that stays on can watch your cameras all day and send alerts to your iPhone and iPad."
        #else
        "On a Mac that stays on, open Reolens > Settings and turn on Always-on Mac. It watches your cameras and sends alerts here."
        #endif
    }
}
