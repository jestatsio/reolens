import SwiftUI

/// Settings > Always-on Mac, on the Mac. iPhone and iPad show `MacStatusSettings`.
struct AlwaysOnMacSettings: View {
    var body: some View {
        ICloudAccountNotice()
        MotionRelayPublisherSection()
    }
}
