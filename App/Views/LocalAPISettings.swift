import SwiftUI
import AppKit
import AppShared

/// Settings > Advanced on the Mac, in Developer Mode or while it's on: the HTTP API (`docs/api/`), off
/// by default and protected with tokens. iPhone and iPad can't keep a server running.
struct LocalAPISettings: View {
    @AppStorage(AppPreferences.runLocalAPIKey) private var runLocalAPI: Bool = false
    @AppStorage(AppPreferences.localAPIThisMacOnlyKey) private var apiThisMacOnly: Bool = true
    @AppStorage(AppPreferences.localAPISnapshotTokenRecordingsKey) private var apiSnapshotTokenRecordings: Bool = false
    @State private var apiToken: String?
    @State private var apiSnapshotToken: String?
    @Environment(CameraStore.self) private var store

    var body: some View {
        // Never hidden while it's on.
        if AppPreferences.showsLocalAPI(developerMode: store.developerMode, isOn: runLocalAPI) {
            Section {
                // Not `onChange`: turned off, this whole section can go away before that runs.
                Toggle(isOn: Binding(get: { runLocalAPI }, set: { on in
                    LocalAPIController.shared.setEnabled(on, store: store)
                    loadAPITokens()
                })) {
                    Text("Local API")
                    Text("Lets other apps on your network use your cameras with a token.")
                }
                if runLocalAPI {
                    if LocalAPIController.shared.startFailed {
                        Label(
                            "Couldn't start. Another app may be using port \(String(store.preferences.localAPIPort)).",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                    }
                    Toggle("This Mac Only", isOn: $apiThisMacOnly)
                        .onChange(of: apiThisMacOnly) { _, newValue in
                            LocalAPIController.shared.setThisMacOnly(newValue, store: store)
                        }
                    LabeledContent("Address") {
                        Text("http://\(apiThisMacOnly ? "127.0.0.1" : Self.lanHost):\(String(store.preferences.localAPIPort))/v1")
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                    }
                    apiTokenRow("Full access token", token: apiToken, kind: .full)
                    apiTokenRow("Snapshot-only token", token: apiSnapshotToken, kind: .snapshotOnly)
                    Toggle(isOn: $apiSnapshotTokenRecordings) {
                        Text("Also Allow Recordings")
                        Text("Lets the snapshot-only token find and download recordings.")
                    }
                    .onChange(of: apiSnapshotTokenRecordings) { _, newValue in
                        LocalAPIController.shared.setSnapshotTokenRecordings(newValue, store: store)
                    }
                }
            }
            .onAppear { loadAPITokens() }
        }
    }

    @ViewBuilder
    private func apiTokenRow(_ title: String, token: String?, kind: LocalAPITokenStore.Kind) -> some View {
        if let token {
            LabeledContent(title) {
                Text(token)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            HStack {
                Button("Copy Token") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(token, forType: .string)
                }
                .accessibilityLabel("Copy \(title)")
                Button("Regenerate") {
                    LocalAPITokenStore.regenerate(kind)
                    loadAPITokens()
                    LocalAPIController.shared.restart(store: store)
                }
                .accessibilityLabel("Regenerate \(title)")
            }
            .font(.caption)
        }
    }

    private func loadAPITokens() {
        apiToken = LocalAPITokenStore.current()
        apiSnapshotToken = LocalAPITokenStore.current(.snapshotOnly)
    }

    /// This Mac's LAN-reachable host name (e.g. "Mac.local"), shown so the
    /// user can point another device at the API. Falls back to localhost.
    private static var lanHost: String {
        let name = ProcessInfo.processInfo.hostName
        return name.isEmpty ? "localhost" : name
    }
}
