import SwiftUI

/// Settings > iCloud & Passwords.
struct PasswordsSettings: View {
    static func status(iCloud: ICloudState) -> GroupStatus? {
        status(
            setup: PasswordSharing.setup(), appleTV: TVCredentialSync.copy(),
            uploadFailed: TVCredentialSync.state.uploadFailed, iCloud: iCloud
        )
    }

    /// "Partly set up" is no warning here: sharing only with iCloud Keychain was a good
    /// choice in 0.10.
    nonisolated static func status(
        setup: SetupState, appleTV: TVCredentialSync.Copy, uploadFailed: Bool, iCloud: ICloudState
    ) -> GroupStatus {
        if appleTV == .leftBehind { return GroupStatus("Old copy in iCloud", needsAttention: true) }
        if appleTV == .on, iCloud == .accountChanged { return GroupStatus("iCloud account changed", needsAttention: true) }
        if appleTV == .on, uploadFailed { return GroupStatus("Apple TV copy not saved", needsAttention: true) }
        switch setup {
        case .off: return GroupStatus("This device only")
        case .partial: return GroupStatus("Partly set up")
        case .on: return GroupStatus("Synced")
        }
    }

    var body: some View {
        ICloudAccountNotice()
        PasswordSharingSection()
        Section {
            LabeledContent(
                "Camera List",
                value: ICloudCameraStorage.shared.isUsingICloud ? "Synced with iCloud Drive" : "This device only"
            )
        }
    }
}

/// The switch, and what came of it. Also a step of the wizard.
struct PasswordSharingSection: View {
    @Environment(CameraStore.self) private var store
    @State private var problems: [PasswordSharing.Problem] = []
    @State private var result: String?

    private var working: Bool { TVCredentialSync.state.isChanging }

    var body: some View {
        let setup = PasswordSharing.setup()
        let copy = TVCredentialSync.copy()
        return Section {
            Toggle(isOn: Binding(get: { setup != .off }, set: { on in
                run {
                    let removesCopy = copy != .none
                    problems = on ? await PasswordSharing.turnOn(store: store) : await PasswordSharing.turnOff(store: store)
                    if !on, problems.isEmpty { result = Self.turnedOff(removedCopy: removesCopy) }
                }
            })) {
                Text("Share camera passwords")
                Text("Saves passwords in iCloud Keychain for your other devices. For Apple TV, saves a private encrypted copy of each camera's address, user name and password in iCloud.")
            }
            .disabled(working || store.camerasAreMissing)
            if store.camerasAreMissing { Text(UnreadableCameraListView.message) }
            if copy == .leftBehind {
                row("A copy of your passwords for Apple TV may still be in iCloud.", button: "Remove") {
                    let ids = store.cameras.map(\.id)
                    problems = await TVCredentialSync.turnOff(cameraIDs: ids) ? [] : [.appleTVCopyNotRemoved]
                }
            } else if setup == .partial {
                row(
                    copy == .on
                        ? "Your other devices don't have your passwords yet."
                        : "Apple TV doesn't have your passwords yet.",
                    button: "Finish"
                ) {
                    problems = await PasswordSharing.turnOn(store: store)
                }
            }
            if working { ProgressView().accessibilityLabel("Working") }
            ForEach(problems, id: \.self) { problem in
                Label(problem.text, systemImage: "exclamationmark.triangle.fill")
            }
            if let result { Text(result).foregroundStyle(.secondary) }
        }
    }

    private func row(_ text: String, button: String, action: @escaping @MainActor () async -> Void) -> some View {
        LabeledContent {
            Button(button) { run(action) }
                .disabled(working || store.camerasAreMissing)
        } label: {
            Text(text)
        }
    }

    /// One change at a time.
    private func run(_ action: @escaping @MainActor () async -> Void) {
        guard !working else { return }
        TVCredentialSync.state.isChanging = true
        problems = []
        result = nil
        Task {
            await action()
            TVCredentialSync.state.isChanging = false
        }
    }

    private static func turnedOff(removedCopy: Bool) -> String {
        (removedCopy ? "Removed the Apple TV copy. " : "")
            + "Passwords in iCloud Keychain stay. If another device shares too, turn it off there."
    }
}
