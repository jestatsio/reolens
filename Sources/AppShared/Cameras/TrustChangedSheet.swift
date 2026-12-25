import SwiftUI

/// Surfaces a TLS-pinning mismatch to the user. Added in 0.4.1
/// alongside trust-on-first-use HTTPS pinning. The hub the user is
/// connecting to presented a different leaf cert than the one
/// recorded on first use — that's either:
///
///   1. The hub was reflashed / reset (legitimate; user should
///      "Trust new certificate").
///   2. A man-in-the-middle on the LAN (very unlikely but possible
///      on misconfigured / hostile networks; user should "Cancel").
///
/// The sheet surfaces both fingerprints so a technically inclined
/// user can verify out-of-band before trusting. AGENTS.md §3 — auth /
/// credentials / TLS PRs surface their reasoning in the UI rather
/// than silently fail.
public struct TrustChangeRequest: Sendable, Equatable, Identifiable {
    public let deviceID: UUID
    public let expected: String
    public let observed: String

    public var id: UUID { deviceID }

    public init(deviceID: UUID, expected: String, observed: String) {
        self.deviceID = deviceID
        self.expected = expected
        self.observed = observed
    }
}

public struct TrustChangedSheet: View {
    @Environment(CameraStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    public let request: TrustChangeRequest

    public init(request: TrustChangeRequest) {
        self.request = request
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label {
                        Text(deviceName.map { "\"\($0)\" presented a different TLS certificate than the one Reolens recorded on first use." } ?? "This camera presented a different TLS certificate than the one Reolens recorded on first use.")
                    } icon: {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundStyle(.orange)
                            .accessibilityLabel("Warning")
                    }
                } footer: {
                    Text("This usually means the camera was reset or its firmware was reflashed. If you didn't reset the camera, cancel and verify what's on your network before trusting the new certificate.")
                }
                Section("Expected") { fingerprint(request.expected) }
                Section("Observed") { fingerprint(request.observed) }
                // In the form and not in the toolbar: on the Mac, the toolbar's
                // main button is also the one that Return presses.
                Section {
                    Button("Trust new certificate") {
                        store.trust(request.observed, for: request.deviceID)
                        store.pendingTrustChange = nil
                        dismiss()
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Camera certificate changed")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) {
                        store.pendingTrustChange = nil
                        dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 420, idealHeight: 480)
        #endif
    }

    private func fingerprint(_ text: String) -> some View {
        Text(text)
            .font(.callout.monospaced())
            .textSelection(.enabled)
    }

    private var deviceName: String? {
        store.cameras.first(where: { $0.id == request.deviceID })?.displayName
    }
}
