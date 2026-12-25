import SwiftUI
import AppKit
import AppShared

/// Settings > Advanced on the Mac, in Developer mode: the HTTP API (`docs/api/`), off
/// by default and protected with tokens. iPhone and iPad can't keep a server running.
struct LocalAPISettings: View {
    @AppStorage(AppPreferences.runLocalAPIKey) private var runLocalAPI: Bool = false
    @AppStorage(AppPreferences.localAPIThisMacOnlyKey) private var apiThisMacOnly: Bool = true
    @AppStorage(AppPreferences.localAPISnapshotTokenRecordingsKey) private var apiSnapshotTokenRecordings: Bool = false
    @State private var apiToken: String?
    @State private var apiSnapshotToken: String?
    @Environment(CameraStore.self) private var store

    var body: some View {
        if store.developerMode {
            Section("Local API") {
                Toggle("Enable the Local HTTP API", isOn: $runLocalAPI)
                    .onChange(of: runLocalAPI) { _, newValue in
                        LocalAPIController.shared.setEnabled(newValue, store: store)
                        loadAPITokens()
                    }
                Text("Serves a read/control REST API for your cameras, secured with a bearer token. Off by default. For Home Assistant, scripts, other local integrations, and the reolens-cli command-line tool (docs/cli-mcp.md) — never the public internet. macOS only; see docs/api/.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if runLocalAPI {
                    Toggle("This Mac only", isOn: $apiThisMacOnly)
                        .onChange(of: apiThisMacOnly) { _, newValue in
                            LocalAPIController.shared.setThisMacOnly(newValue, store: store)
                        }
                    Text("Closes the API to the rest of your network. Turn off if another device, such as Home Assistant, uses it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    LabeledContent("URL") {
                        Text("http://\(apiThisMacOnly ? "127.0.0.1" : Self.lanHost):\(store.preferences.localAPIPort)/v1")
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                    apiTokenRow("Full access token", token: apiToken, kind: .full)
                    apiTokenRow("Snapshot-only token", token: apiSnapshotToken, kind: .snapshotOnly)
                    Text("The snapshot-only token can list cameras and take snapshots. It can't move or restart a camera, change settings, or see camera addresses. Use it for AI agents.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("Also allow recordings", isOn: $apiSnapshotTokenRecordings)
                        .onChange(of: apiSnapshotTokenRecordings) { _, newValue in
                            LocalAPIController.shared.setSnapshotTokenRecordings(newValue, store: store)
                        }
                    Text("Lets the snapshot-only token find and download every camera's recordings and read their descriptions.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
