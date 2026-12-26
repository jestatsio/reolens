import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The first page of the wizard.
struct WelcomeStep: View {
    @Environment(AppHome.self) private var home

    var body: some View {
        SetupPage(
            "Welcome to Reolens",
            text: "An independent app for your Reolink cameras. No account, no ads, no tracking.",
            next: SetupButton(title: "Set Up") { home.begin(home.facts()) },
            other: home.sample == nil ? nil : SetupButton(title: "Try a Demo") { Task { await home.openDemo() } },
            skip: SetupButton(title: "Skip Setup") { home.finishSetup() }
        ) {
            if let icon = Self.icon {
                Section {
                    icon
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 128, maxHeight: 128)
                        .clipShape(.rect(cornerRadius: Self.iconCorner))
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    /// Platform difference: only the Mac hands out the app's icon, with its round
    /// corners. iPhone and iPad have it as a square picture in the app.
    private static var icon: Image? {
        #if os(macOS)
        Image(nsImage: NSApplication.shared.applicationIconImage)
        #else
        let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let name = (primary?["CFBundleIconFiles"] as? [String])?.last ?? primary?["CFBundleIconName"] as? String
        return name.flatMap { UIImage(named: $0) }.map { Image(uiImage: $0) }
        #endif
    }

    private static var iconCorner: CGFloat {
        #if os(macOS)
        0
        #else
        28
        #endif
    }
}
