import SwiftUI

/// Settings > Advanced. `macTools` are views that only the Mac app can build.
struct AdvancedSettings<MacTools: View>: View {
    @ViewBuilder let macTools: MacTools
    @Environment(CameraStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Section {
            Toggle(isOn: $store.developerMode) {
                Text("Developer Mode")
                Text("Shows extra tools and details for troubleshooting.")
            }
        }
        Section {
            NavigationLink {
                DiagnosticsCenterView()
            } label: {
                Label("Diagnostics", systemImage: "stethoscope")
            }
            NavigationLink {
                Form { RelayDiagnosticsSection() }
                    .formStyle(.grouped)
                    .navigationTitle("Push Diagnostics")
                    .toolbarTitleDisplayMode(.inline)
            } label: {
                Label("Push Diagnostics", systemImage: "antenna.radiowaves.left.and.right")
            }
        }
        macTools
    }
}
