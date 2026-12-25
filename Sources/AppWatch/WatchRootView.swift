#if !os(macOS)
import SwiftUI

/// Top-level view of the Reolens watch app. Everything on screen comes
/// from the package the iPhone app sends over WatchConnectivity.
public struct WatchRootView: View {
    @State private var model = WatchModel()
    #if os(watchOS)
    /// Held here because `WCSession.delegate` is weak.
    @State private var receiver: WatchReceiver?
    #endif

    public init() {}

    public var body: some View {
        NavigationStack {
            WatchCameraListView()
                .navigationTitle("Cameras")
        }
        .environment(model)
        #if os(watchOS)
        .task {
            guard receiver == nil else { return }
            let started = WatchReceiver(model: model)
            receiver = started
            started.start()
        }
        #endif
    }
}
#endif
