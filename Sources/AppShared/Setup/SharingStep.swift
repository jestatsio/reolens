import SwiftUI

struct SharingStep: View {
    @Environment(AppHome.self) private var home

    var body: some View {
        SetupPage(
            "Share Camera Passwords",
            text: "Your other devices can use these cameras without typing the passwords again. Apple TV needs this.",
            next: SetupButton(title: "Continue") { home.goOn(from: .sharing, home.facts()) }
        ) {
            ICloudAccountNotice()
            PasswordSharingSection()
        }
    }
}
