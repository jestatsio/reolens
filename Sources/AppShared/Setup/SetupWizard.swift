import SwiftUI

/// Gets a new user from the first launch to live video.
///
/// Escape does nothing, so that nobody skips a step by accident.
struct SetupWizard: View {
    @Environment(AppHome.self) private var home

    var body: some View {
        @Bindable var home = home
        NavigationStack(path: $home.setupPath) {
            WelcomeStep()
                .navigationDestination(for: SetupStep.self) { step in
                    page(for: step)
                        .toolbarTitleDisplayMode(.inline)
                }
        }
    }

    @ViewBuilder
    private func page(for step: SetupStep) -> some View {
        switch step {
        case .passwords: PasswordsStep()
        case .find: FindStep()
        case .live(let id): LiveStep(id: id)
        case .alerts: AlertsStep()
        case .alwaysOnMac: AlwaysOnMacStep()
        case .sharing: SharingStep()
        case .away: AwayStep()
        }
    }
}
