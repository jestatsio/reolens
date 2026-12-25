import SwiftUI

/// Settings > Advanced. `macTools` are views that only the Mac app can build.
struct AdvancedSettings<MacTools: View>: View {
    @ViewBuilder let macTools: MacTools
    @Environment(CameraStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Section("Developer") {
            Toggle("Developer mode", isOn: $store.developerMode)
            Text("Surfaces diagnostic UI for debugging: raw JSON popovers in the recordings view and other low-level inspection tools. Off by default.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        Section("Diagnostics") {
            NavigationLink {
                DiagnosticsCenterView()
            } label: {
                Label("Diagnostics Center", systemImage: "stethoscope")
            }
            Text("Browse the local error log. Captures network, playback, schedule, and notification failures so support threads can be specific. Nothing is uploaded — the log stays on this device.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        RelayDiagnosticsSection()
        macTools
    }
}
