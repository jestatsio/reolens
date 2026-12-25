import SwiftUI
import ReolinkAPI

/// The add-camera form on Mac, iPhone and iPad: cameras found on the network to
/// choose from, an address to type instead, and one user name and password for
/// all of them. Signs in before it saves. `AddCameraView` shows it as a sheet with two
/// pages, the cameras and then the password. `FindStep` shows it as one page of the wizard.
///
/// Platform differences:
/// - In the sheet, the button that adds is at the bottom on iPhone and iPad. The second
///   page has a Back button of its own on the Mac, where a sheet has no bar for one.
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
        "The first time, the system asks if Reolens may find devices on your local network. Choose Allow, or Reolens can't reach your cameras."

    @Environment(CameraStore.self) private var store

    @State private var password = ""
    @State private var fieldErrors: [CameraEntryDraft.Field: String] = [:]
    @FocusState private var focusedField: CameraEntryDraft.Field?
    @FocusState private var passwordHasFocus: Bool
    @State private var showsAdvanced = false

    /// The sheet's second page.
    @State private var showsSignIn = false
    /// Whether the second page is for an address, and not for cameras from the first.
    @State private var typesAddress = false

    /// Bumped to start a scan. 0 means that nobody asked for one yet.
    @State private var scanRequest = 0
    /// The last one that is done. The second page covers the first, which stops a scan.
    @State private var scanned = 0
    /// Bumped to sign in. 0 on a new second page, or it would sign in by itself.
    @State private var addRequest = 0

    private var targets: [AddCameras.Target] { model.targets(typed: draft, in: store.cameras) }

    private var canAdd: Bool {
        !targets.isEmpty && !model.isSigningIn && !password.isEmpty
            && !draft.username.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var addTitle: String {
        if targets.count > 1 { return "Add \(targets.count) Cameras" }
        return onlyDevice?.isHub == true ? "Add \(onlyDevice?.kindHint ?? "Hub")" : "Add Camera"
    }

    private var onlyDevice: DiscoveredDevice? { targets.count == 1 ? targets.first.flatMap(device) : nil }

    private func device(_ target: AddCameras.Target) -> DiscoveredDevice? {
        guard case .found(let host) = target else { return nil }
        return model.scan.devices.first { $0.host == host }
    }

    var body: some View {
        page
            // Tied to the form, so closing it stops it.
            .task(id: scanRequest) {
                if scanRequest > 0 {
                    guard scanRequest > scanned else { return }
                    await model.scan(store.preferences)
                    if !Task.isCancelled { scanned = scanRequest }
                    announceScan()
                } else if setup == nil, AddCameras.scansAtOnce(store.preferences) {
                    scanRequest = 1
                }
            }
    }

    /// On the page that adds, so leaving it stops that.
    private func adds(_ page: some View) -> some View {
        page
            .task(id: addRequest) {
                if addRequest > 0 { await add() }
            }
            .cameraListSaveAlert(isPresented: $model.saveFailed)
    }

    @ViewBuilder
    private var page: some View {
        if let setup {
            adds(SetupPage(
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
                Group {
                    scanSection
                    // Next to the cameras it is about, where it can be seen.
                    anywaySection
                    addressSection
                    signInSection
                }
                .disabled(model.isSigningIn)
                passwordNote
            })
        } else {
            camerasPage
        }
    }

    private var passwordNote: some View {
        Section {
            Text("The password stays on this device unless you turn on sharing in Settings.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - The sheet's pages

    private var camerasPage: some View {
        Form {
            scanSection
            Section {
                Button("Enter Address Manually…") { showSignIn(typesAddress: true) }
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Continue") { showSignIn(typesAddress: false) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!hasChosen)
            }
        }
        .navigationDestination(isPresented: $showsSignIn) { signInPage }
    }

    private var hasChosen: Bool {
        model.scan.devices.contains { model.chosen.contains($0.host) && AddCameras.saved($0.host, in: store.cameras) == nil }
    }

    /// The second page is for one or the other, so what the last one was for goes.
    private func showSignIn(typesAddress: Bool) {
        if typesAddress != self.typesAddress || !typesAddress {
            draft = CameraEntryDraft(displayName: "", host: "", port: "80", username: draft.username)
            showsAdvanced = false
            model.typedChanged()
        }
        if typesAddress { model.chooseNone() }
        self.typesAddress = typesAddress
        fieldErrors = [:]
        addRequest = 0
        showsSignIn = true
    }

    private var signInPage: some View {
        adds(
            Form {
                Section { signInHeader }
                Group {
                    if typesAddress {
                        addressSection
                    } else {
                        chosenSection
                    }
                    anywaySection
                    signInSection
                }
                .disabled(model.isSigningIn)
                passwordNote
            }
            .formStyle(.grouped)
            #if os(macOS)
            .navigationBarBackButtonHidden()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back") { showsSignIn = false }
                }
                ToolbarItem(placement: .confirmationAction) { addButton }
            }
            #else
            .safeAreaInset(edge: .bottom) {
                addButton
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationTitle("Sign In")
            .onAppear {
                if typesAddress { focusedField = .host } else { passwordHasFocus = true }
            }
        )
    }

    private var addButton: some View {
        Button { addRequest += 1 } label: {
            Text(addTitle)
                #if os(iOS)
                .frame(maxWidth: .infinity)
                #endif
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!canAdd)
    }

    private var signInHeader: some View {
        VStack(spacing: 8) {
            Image(systemName: onlyDevice?.symbol ?? "video.fill")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(typesAddress ? "Camera or Hub" : onlyDevice.map { $0.name ?? $0.host } ?? "\(targets.count) Cameras")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Text("Sign in with the username and password you set in the Reolink app.")
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
    }

    /// The cameras from the first page. One alone is in the title already.
    @ViewBuilder
    private var chosenSection: some View {
        if targets.count > 1 {
            Section {
                ForEach(targets, id: \.self) { target in
                    if let found = device(target) {
                        Label(found.name ?? found.host, systemImage: found.symbol)
                        attemptRows(target)
                    }
                }
            }
        } else if let target = targets.first {
            Section {
                attemptRows(target)
                nameField
            }
        }
    }

    /// What it means first, and what to do about it behind "Details".
    @ViewBuilder
    private func attemptRows(_ target: AddCameras.Target) -> some View {
        if let attempt = model.attempts[target] {
            AttemptLine(attempt: attempt)
            if case .failed(let reason) = attempt, let details = reason.details {
                DisclosureGroup("Details") {
                    Text(details)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .font(.footnote)
            }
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
                Label("Reolens isn't allowed on your local network", systemImage: "lock.shield")
                Text("Turn it on in Settings > Privacy & Security > Local Network.")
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
                    Text("Check that the camera is on, and that this device is on the same network. You can also type its address.")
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
            LabeledField("Address") {
                TextField("Address", text: $draft.host, prompt: Text(verbatim: "192.168.1.20"))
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
            }
            inlineError(.host)
            attemptRows(.typed)
            nameField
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
            if setup != nil { Text("Or Type an Address") }
        }
    }

    private var nameField: some View {
        LabeledField("Name") {
            TextField("Name", text: $draft.displayName, prompt: Text("Optional"))
                #if os(iOS)
                .textInputAutocapitalization(.words)
                #endif
        }
        // One name for several cameras makes no sense.
        .disabled(targets.count > 1 && !targets.contains(.typed))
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
            LabeledField("Password") {
                SecureField("Password", text: $password, prompt: Text("Required"))
                    .focused($passwordHasFocus)
            }
        } header: {
            if setup != nil { Text("Sign In") }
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

/// The Mac shows a field's name beside it. iPhone and iPad show it only inside an
/// empty field that has no example.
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
                Image(systemName: device.symbol)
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
}

private extension DiscoveredDevice {
    var symbol: String {
        switch kindHint {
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
