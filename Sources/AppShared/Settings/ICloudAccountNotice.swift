import SwiftUI

/// Asks before anything goes to another iCloud account than before. Shows nothing
/// while the account is the same.
struct ICloudAccountNotice: View {
    @State private var iCloud = ICloudState.current

    var body: some View {
        if iCloud == .accountChanged {
            Section {
                Label(
                    "This device now uses a different iCloud account. Nothing is sent to iCloud until you allow it, including alerts and passwords for Apple TV.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                Button("Use This Account") {
                    CloudKitAccountIdentityGuard.reset()
                    iCloud = .current
                }
            }
        }
    }
}
