import SwiftUI

/// What the main window shows: the demo, the wizard, What's New, or the app's
/// own `screens`.
///
/// Needs an `AppHome` and the user's `CameraStore` in the environment.
public struct HomeRoot<Screens: View>: View {
    private let screens: () -> Screens

    @Environment(AppHome.self) private var home

    public init(@ViewBuilder screens: @escaping () -> Screens) { self.screens = screens }

    public var body: some View {
        if let demo = home.demo {
            // Not a safe area inset: the navigation bar would lie under it.
            VStack(spacing: 0) {
                DemoBar()
                screens()
            }
            .environment(demo)
            .defaultAppStorage(demo.preferences.defaults)
            .environment(\.leaveDemoAndSetUp) { home.leaveDemo(toSetUp: true) }
            // So that nothing a screen remembers moves between the homes.
            .id(ObjectIdentifier(demo))
        } else {
            switch home.screen {
            case .app: screens()
            case .setup: SetupWizard()
            case .whatsNew: WhatsNewScreen()
            }
        }
    }
}
