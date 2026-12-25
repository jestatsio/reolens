import SwiftUI

/// Settings > iCloud & Passwords.
struct PasswordsSettings: View {
    @MainActor static func status(iCloud: ICloudState) -> GroupStatus? { nil }

    var body: some View {
        ICloudAccountNotice()
        ICloudKeychainSyncSection()
        // Shown only to people who already turned it on, until the
        // Apple TV app ships.
        CameraCredentialSyncSection()
    }
}
