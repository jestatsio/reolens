import SwiftUI

/// The cameras came from iCloud, but not their passwords.
struct PasswordsStep: View {
    @Environment(AppHome.self) private var home
    @Environment(CameraStore.self) private var store
    @State private var enteringPassword: CameraEntry?
    /// The cameras that got their password here, in that order.
    @State private var entered: [CameraEntry.ID] = []

    var body: some View {
        SetupPage(
            "Your Cameras Are Here",
            text: "This list came from iCloud. Passwords don't come with it, so enter each camera's password once on this device.",
            next: SetupButton(title: "Continue", isEnabled: store.cameras.contains { store.session(for: $0.id) != nil }, action: goOn),
            skip: SetupButton(title: "Skip") { home.goOn(from: .passwords, home.facts()) }
        ) {
            Section {
                ForEach(store.orderedCameras()) { row($0) }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if entered.isEmpty { Text(AddCameraForm.permissionText) }
                    Text("Or turn on Share camera passwords on a device that has them, in Settings > iCloud & Passwords.")
                }
            }
            Section {
                Button("Add Another Camera", systemImage: "plus") { home.setupPath.append(.find) }
            }
        }
        // Only these. The others would bring up the system's question about the
        // local network before the person did anything.
        .connecting(entered.compactMap { store.session(for: $0) })
        .sheet(item: $enteringPassword) { EnterPasswordSheet(entry: $0) }
        .onChange(of: enteringPassword) { old, new in
            guard let old, new == nil, !entered.contains(old.id), store.session(for: old.id) != nil else { return }
            entered.append(old.id)
        }
        .task {
            // Nothing tells the app when iCloud Keychain brings a password.
            while !Task.isCancelled {
                for camera in store.cameras { _ = store.session(for: camera.id) }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func row(_ entry: CameraEntry) -> some View {
        LabeledContent(entry.displayName) {
            let reach = store.reach(of: entry.id)
            switch reach {
            case .needsPassword:
                Button("Enter Password…") { enteringPassword = entry }
                    .accessibilityLabel("Enter Password for \(entry.displayName)")
            case .notConnected:
                Text("Has a password")
            case .failed:
                Label("Can't connect", systemImage: "exclamationmark.triangle.fill")
                Button("Update Password…") { enteringPassword = entry }
                    .accessibilityLabel("Update Password for \(entry.displayName)")
            case .connecting:
                Text(reach.text)
            case .connected:
                Label(reach.text, systemImage: "checkmark.circle.fill")
            }
        }
    }

    private func goOn() {
        if let first = entered.first(where: { store.session(for: $0) != nil }) {
            home.setupPath.append(.live(first))
        } else {
            home.goOn(from: .passwords, home.facts())
        }
    }
}
