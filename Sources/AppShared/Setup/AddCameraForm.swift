import SwiftUI
import ReolinkAPI

/// The add-camera form on Mac, iPhone and iPad: cameras found on the network to
/// choose from, an address to type instead, and one user name and password for
/// all of them. Signs in before it saves. `AddCameraView` shows it as a sheet, and
/// `FindStep` as a page of the wizard.
///
/// Platform differences:
/// - The Mac scans as soon as the form opens. iPhone and iPad wait for a tap the
///   very first time, because that scan brings up the system's Local Network
///   question (AGENTS.md §3).
/// - Only iPhone and iPad have address and number keyboards.
///
/// The password goes to the camera and the store, and nowhere else. Nothing here
/// logs.
struct AddCameraForm: View {
    @Bindable var model: AddCameras
    @Binding var draft: CameraEntryDraft
    /// Set in the wizard. Then it is a `SetupPage`, and nothing is looked for before a tap.
    var setup: Setup?
    /// All that the person chose is saved. Gets every new camera.
    let onAdded: ([CameraEntry.ID]) -> Void

    struct Setup {
        let skipTitle: String
        let skip: () -> Void
        /// Cameras that came from iCloud and can't be used yet.
        let needPassword: Int
        let enterPasswords: () -> Void
    }

    static let permissionText =
        "The first time, the system asks if Reolens may find devices on your local network. Choose Allow. Without it, Reolens can't reach your cameras, even if you type an address."

    @Environment(CameraStore.self) private var store

    @State private var password = ""
    @State private var fieldErrors: [CameraEntryDraft.Field: String] = [:]
    @FocusState private var focusedField: CameraEntryDraft.Field?
    @State private var showsAdvanced = false

    /// Bumped to start a scan. 0 means that nobody asked for one yet.
    @State private var scanRequest = 0
    /// Bumped to sign in.
    @State private var addRequest = 0

    private var targets: [AddCameras.Target] { model.targets(typed: draft, in: store.cameras) }

    private var canAdd: Bool {
        !targets.isEmpty && !model.isSigningIn && !password.isEmpty
            && !draft.username.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// A long one leaves no room for the title of the sheet on a small iPhone.
    private var addTitle: String {
        #if os(macOS)
        targets.count > 1 ? "Add \(targets.count) Cameras" : "Add Camera"
        #else
        targets.count > 1 ? "Add \(targets.count)" : "Add"
        #endif
    }

    var body: some View {
        page
            // Both are tied to the form, so closing it stops them.
            .task(id: scanRequest) {
                if scanRequest > 0 {
                    await model.scan(store.preferences)
                    announceScan()
                } else if setup == nil, AddCameras.scansAtOnce(store.preferences) {
                    scanRequest = 1
                }
            }
            .task(id: addRequest) {
                if addRequest > 0 { await add() }
            }
            .cameraListSaveAlert(isPresented: $model.saveFailed)
    }

    @ViewBuilder
    private var page: some View {
        if let setup {
            SetupPage(
                "Find Your Camera",
                text: "Look for cameras on your network, or type an address. For a Home Hub, use the hub's address and password.",
                next: SetupButton(title: "Sign In", isEnabled: canAdd) { addRequest += 1 },
                skip: SetupButton(title: setup.skipTitle, isEnabled: !model.isSigningIn, action: setup.skip)
            ) {
                if setup.needPassword > 0 {
                    Section {
                        LabeledContent(setup.needPassword == 1 ? "1 camera came from iCloud." : "\(setup.needPassword) cameras came from iCloud.") {
                            Button("Enter Passwords", action: setup.enterPasswords)
                        }
                    }
                    .disabled(model.isSigningIn)
                }
                sections
            }
        } else {
            Form { sections }
                .formStyle(.grouped)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(addTitle) { addRequest += 1 }
                            .accessibilityLabel(targets.count > 1 ? "Add \(targets.count) Cameras" : "Add Camera")
                            .keyboardShortcut(.defaultAction)
                            .disabled(!canAdd)
                    }
                }
        }
    }

    @ViewBuilder
    private var sections: some View {
        Group {
            scanSection
            // Next to the cameras it is about, where it can be seen.
            anywaySection
            addressSection
            signInSection
        }
        .disabled(model.isSigningIn)
        Section {
            Text("Passwords are stored on this device's Keychain. Your camera list and grid layout sync across devices via iCloud; passwords do not leave the device they were entered on unless you turn on sharing in Settings.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// The wizard has room for one thing at a time, so VoiceOver says when it is done.
    private func announceScan() {
        guard setup != nil, !Task.isCancelled, !model.isDenied else { return }
        let count = model.scan.devices.count
        AccessibilityNotification.Announcement(
            count == 0 ? "No cameras found" : count == 1 ? "1 camera found" : "\(count) cameras found"
        ).post()
    }

    // MARK: - Cameras on the network

    private var scanSection: some View {
        Section {
            if model.isDenied {
                Label("Local Network access denied", systemImage: "lock.shield")
                Text("Reolens needs Local Network permission to discover cameras. Open Settings → Privacy & Security → Local Network → Reolens to allow it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(model.scan.devices) { device in
                FoundCameraRow(
                    device: device,
                    saved: AddCameras.saved(device.host, in: store.cameras),
                    isChosen: model.chosen.contains(device.host),
                    attempt: model.attempts[.found(device.host)]
                ) { model.toggle(device.host) }
            }
            if model.isScanning {
                ProgressView(value: model.scan.tried) {
                    Text("Looking for cameras…")
                }
            } else {
                if model.hasScanned, model.scan.devices.isEmpty, !model.isDenied {
                    Label("No cameras found", systemImage: "antenna.radiowaves.left.and.right.slash")
                    Text("Reolens couldn't find any Reolink devices on this network. If your camera is on another network, type its address below. Also check that Reolens is allowed under Local Network in the Privacy & Security settings.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button {
                    scanRequest += 1
                } label: {
                    if scanRequest == 0 {
                        Label("Look for Cameras", systemImage: "antenna.radiowaves.left.and.right")
                    } else {
                        Label("Scan Again", systemImage: "arrow.clockwise")
                    }
                }
            }
        } header: {
            Text("Cameras on Your Network")
        } footer: {
            if scanRequest == 0 {
                Text(Self.permissionText)
            }
        }
    }

    // MARK: - A typed address

    private var addressSection: some View {
        Section {
            TextField("Host or IP", text: $draft.host)
                .accessibilityLabel("Host or IP")
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
                .focused($focusedField, equals: .host)
                .onChange(of: draft.host) {
                    fieldErrors[.host] = nil
                    model.typedChanged()
                }
            inlineError(.host)
            if let attempt = model.attempts[.typed] { AttemptLine(attempt: attempt) }
            TextField("Display name (optional)", text: $draft.displayName)
                .accessibilityLabel("Display name, optional")
                .textContentType(.name)
                #if os(iOS)
                .textInputAutocapitalization(.words)
                #endif
                // One name for several cameras makes no sense.
                .disabled(targets.count > 1 && !targets.contains(.typed))
            DisclosureGroup("Advanced", isExpanded: $showsAdvanced) {
                LabeledField("Port") {
                    TextField("Port", text: $draft.port)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                        .focused($focusedField, equals: .port)
                        .onChange(of: draft.port) {
                            fieldErrors[.port] = nil
                            fieldErrors[.host] = nil
                            model.typedChanged()
                        }
                }
                inlineError(.port)
                Toggle("Use HTTPS", isOn: $draft.useHTTPS)
                Picker("Preferred codec", selection: $draft.preferredCodec) {
                    Text("H.264").tag(VideoCodec.h264)
                    Text("H.265 (4K / 8MP)").tag(VideoCodec.h265)
                }
            }
        } header: {
            Text("Or Type an Address")
        }
    }

    // MARK: - Signing in

    private var signInSection: some View {
        Section {
            LabeledField("Username") {
                TextField("Username", text: $draft.username)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
                    .focused($focusedField, equals: .username)
                    .onChange(of: draft.username) {
                        fieldErrors[.username] = nil
                        fieldErrors[.host] = nil
                    }
            }
            inlineError(.username)
            SecureField("Password", text: $password)
                .accessibilityLabel("Password")
        } header: {
            Text("Sign In")
        } footer: {
            if targets.count > 1 {
                Text("Reolens uses this for \(targets.count == 2 ? "both" : "all \(targets.count)") cameras. Add cameras with another password separately.")
            }
        }
    }

    /// For a camera that is switched off, or that only another network reaches.
    @ViewBuilder
    private var anywaySection: some View {
        let count = model.unreachable(typed: draft, in: store.cameras).count
        if count > 0, !model.isSigningIn {
            Section {
                Button("Add Anyway") {
                    var fields = draft
                    let outcome = model.addAnyway(typed: &fields, password: password, to: store)
                    draft = fields
                    show(outcome)
                }
                .disabled(password.isEmpty)
            } footer: {
                Text(count == 1
                    ? "Saves the camera that Reolens couldn't sign in to. Reolens keeps trying to connect to it."
                    : "Saves the \(count) cameras that Reolens couldn't sign in to. Reolens keeps trying to connect to them.")
            }
        }
    }

    @ViewBuilder
    private func inlineError(_ field: CameraEntryDraft.Field) -> some View {
        if let message = fieldErrors[field] {
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    private func add() async {
        var fields = draft
        let before = model.added.count
        guard let outcome = await model.add(typed: &fields, password: password, to: store) else { return }
        draft = fields
        show(outcome)
        if outcome == .someLeft {
            let new = model.added.count - before, left = targets.count
            let text = "\(new == 1 ? "1 camera" : "\(new) cameras") added. \(left == 1 ? "1 camera" : "\(left) cameras") not added."
            AccessibilityNotification.Announcement(text).post()
        }
    }

    private func show(_ outcome: AddCameras.Outcome) {
        switch outcome {
        case .invalid(let errors):
            fieldErrors = errors
            if errors[.port] != nil { showsAdvanced = true }
            // Scrolls to it: the found cameras can push the fields off screen.
            focusedField = [.host, .port, .username].first { errors[$0] != nil }
        case .someLeft: break
        case .allAdded: onAdded(model.added)
        }
    }
}

/// The Mac shows a field's name beside it. iPhone and iPad show it only while the
/// field is empty, and these start with a value.
private struct LabeledField<Field: View>: View {
    let name: String
    @ViewBuilder let field: Field

    init(_ name: String, @ViewBuilder field: () -> Field) {
        self.name = name
        self.field = field()
    }

    var body: some View {
        #if os(macOS)
        field
        #else
        LabeledContent(name) {
            field.multilineTextAlignment(.trailing)
        }
        #endif
    }
}

/// A camera from the scan. A tap chooses it, or not anymore.
private struct FoundCameraRow: View {
    let device: DiscoveredDevice
    /// Set if it is in the list already. Then it can't be chosen.
    let saved: CameraEntry?
    let isChosen: Bool
    let attempt: AddCameras.Attempt?
    let toggle: () -> Void

    @Environment(\.dynamicTypeSize) private var textSize

    private var name: String? { saved?.displayName ?? device.name }

    var body: some View {
        if saved == nil {
            Button(action: toggle) { content }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
        } else {
            content.accessibilityElement(children: .combine)
        }
    }

    private var content: some View {
        // Side by side, the largest text would have room for a few letters only.
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            if !textSize.isAccessibilitySize {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(minWidth: 24)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(name ?? device.host)
                Text(name == nil ? device.kindHint : "\(device.kindHint) · \(device.host)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if device.isHub {
                    Text("Its cameras come with it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let attempt { AttemptLine(attempt: attempt) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if saved != nil {
                Text("Added")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isChosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
            }
        }
        .contentShape(.rect)
    }

    private var icon: String {
        switch device.kindHint {
        case "Hub": "house.fill"
        case "NVR": "rectangle.stack.fill"
        default: "video.fill"
        }
    }
}

/// What happened when Reolens signed in to the camera.
private struct AttemptLine: View {
    let attempt: AddCameras.Attempt

    var body: some View {
        switch attempt {
        case .signingIn:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
                Text("Signing in…")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        case .failed(let reason):
            // A label would get the wide gap of a list row.
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .accessibilityHidden(true)
                Text(reason.shortText)
            }
            .font(.caption)
            .foregroundStyle(.red)
        }
    }
}
