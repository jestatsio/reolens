import SwiftUI
import ReolinkAPI

/// The add-camera sheet on Mac, iPhone and iPad: cameras found on the network
/// first, then the fields to type or check. Saves through `CameraStore.add`.
///
/// Platform differences:
/// - The Mac scans as soon as the sheet opens. iPhone and iPad wait for a tap,
///   because the first scan brings up the system's Local Network question
///   (AGENTS.md §3).
/// - Only iPhone and iPad have address and number keyboards, and an inline title.
/// - Only the Mac needs a minimum sheet size.
/// - Only the Mac shows the address as the empty name field's prompt, because
///   only it has a separate label beside the field.
///
/// The password is handed to the store and nowhere else. Nothing here logs.
public struct AddCameraView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(CameraStore.self) private var store

    @State private var draft = CameraEntryDraft(displayName: "", host: "", port: "80", username: "admin")
    @State private var password = ""
    @State private var fieldErrors: [CameraEntryDraft.Field: String] = [:]
    @FocusState private var focusedField: CameraEntryDraft.Field?

    /// Bumped to start a scan. 0 means the user hasn't asked for one.
    #if os(macOS)
    @State private var scanRequest = 1
    #else
    @State private var scanRequest = 0
    #endif
    /// `nil` until a scan has finished.
    @State private var devices: [DiscoveredDevice]?
    @State private var isScanning = false
    @State private var progress: Double = 0
    @State private var subnet = ""
    @State private var permissionDenied = false
    @State private var saveFailed = false

    public init() {}

    private var canAdd: Bool {
        !draft.host.trimmingCharacters(in: .whitespaces).isEmpty
            && !draft.username.trimmingCharacters(in: .whitespaces).isEmpty
            && !password.isEmpty
    }

    /// The found camera whose address is in the form, if any.
    private var pickedDevice: DiscoveredDevice? {
        devices?.first { $0.host == draft.host }
    }

    public var body: some View {
        NavigationStack {
            Form {
                scanSection
                deviceSection
                credentialsSection
                Section("Stream") {
                    Picker("Preferred codec", selection: $draft.preferredCodec) {
                        Text("H.264").tag(VideoCodec.h264)
                        Text("H.265 (4K / 8MP)").tag(VideoCodec.h265)
                    }
                }
                Section {
                    Text("Passwords are stored on this device's Keychain. Your camera list and grid layout sync across devices via iCloud; passwords do not leave the device they were entered on unless you turn on sharing in Settings.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Add Camera")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add", action: submit)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canAdd)
                }
            }
            // Tied to the sheet, so closing it cancels a running scan.
            .task(id: scanRequest) {
                if scanRequest > 0 { await runScan() }
            }
            .cameraListSaveAlert(isPresented: $saveFailed)
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 560)
        #endif
    }

    // MARK: - Scan

    private var scanSection: some View {
        Section {
            if permissionDenied {
                Label("Local Network access denied", systemImage: "lock.shield")
                Text("Reolens needs Local Network permission to discover cameras. Open Settings → Privacy & Security → Local Network → Reolens to allow it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(devices ?? []) { device in
                deviceRow(device)
            }
            if isScanning {
                ProgressView(value: progress) {
                    Text("Searching the local network")
                } currentValueLabel: {
                    Text(subnet.isEmpty ? "Detecting subnet…" : "Scanning \(subnet).1 – \(subnet).254")
                }
                Text("Cameras typically appear within 3 seconds.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                if devices?.isEmpty == true {
                    Label("No cameras found", systemImage: "antenna.radiowaves.left.and.right.slash")
                    Text("Reolens couldn't find any Reolink devices on this network. If your camera is on a different VLAN or only reachable by hostname, enter its address below. Also check that Reolens is allowed under Local Network in the Privacy & Security settings.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button {
                    scanRequest += 1
                } label: {
                    if scanRequest == 0 {
                        Label("Scan local network for cameras", systemImage: "antenna.radiowaves.left.and.right")
                    } else {
                        Label("Scan Again", systemImage: "arrow.clockwise")
                    }
                }
            }
        } header: {
            Text("Cameras on Your Network")
        } footer: {
            if !isScanning, !permissionDenied, !subnet.isEmpty {
                Text("Scanned \(subnet).1 – \(subnet).254")
            } else if scanRequest == 0 {
                Text("Reolens looks for cameras on your Wi-Fi network using Bonjour and a one-time HTTP scan. You'll be asked for Local Network permission the first time.")
            }
        }
    }

    private func deviceRow(_ device: DiscoveredDevice) -> some View {
        let isPicked = device.host == draft.host
        let isUnnamed = device.displayName == device.host
        return Button {
            draft.apply(device)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: iconName(for: device.kindHint))
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(device.displayName)
                        .font(isUnnamed ? .body.monospacedDigit() : .body)
                    HStack(spacing: 6) {
                        if !isUnnamed {
                            Text(device.host).monospacedDigit()
                            Text("·").accessibilityHidden(true)
                        }
                        Text(device.kindHint)
                        if !device.confirmedReolink {
                            Text("·").accessibilityHidden(true)
                            Text("HTTP only").foregroundStyle(.orange)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if isPicked {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    private func iconName(for kindHint: String) -> String {
        let lower = kindHint.lowercased()
        if lower.contains("hub") { return "house.fill" }
        if lower.contains("nvr") { return "rectangle.stack.fill" }
        return "video.fill"
    }

    private func runScan() async {
        isScanning = true
        progress = 0
        permissionDenied = false
        subnet = CameraDiscovery.primarySubnetPrefix() ?? ""
        let outcome = await CameraDiscovery.shared.scanWithPermissionGate(progress: { p in
            Task { @MainActor in progress = p }
        })
        switch outcome {
        case .permissionDenied:
            permissionDenied = true
            devices = nil
        case .success(let found):
            devices = found
        }
        isScanning = false
    }

    // MARK: - Fields

    private var deviceSection: some View {
        Section("Device") {
            TextField("Display name (optional)", text: $draft.displayName, prompt: namePrompt)
                .textContentType(.name)
                #if os(iOS)
                .textInputAutocapitalization(.words)
                #endif
            TextField("Host or IP", text: $draft.host)
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
                .focused($focusedField, equals: .host)
                .onChange(of: draft.host) { fieldErrors[.host] = nil }
            inlineError(.host)
            TextField("Port", text: $draft.port)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .focused($focusedField, equals: .port)
                .onChange(of: draft.port) {
                    fieldErrors[.port] = nil
                    fieldErrors[.host] = nil
                }
            inlineError(.port)
            Toggle("Use HTTPS", isOn: $draft.useHTTPS)
        }
    }

    /// The Mac shows the label beside the field, so the empty field can show the
    /// name it will get. iPhone and iPad need the label as the placeholder.
    private var namePrompt: Text? {
        #if os(macOS)
        draft.host.isEmpty ? nil : Text(draft.host)
        #else
        nil
        #endif
    }

    private var credentialsSection: some View {
        Section(pickedDevice.map { "Sign in to \($0.displayName)" } ?? "Credentials") {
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
            inlineError(.username)
            SecureField("Password", text: $password)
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

    private func submit() {
        switch draft.validate(existing: store.cameras) {
        case .invalid(let errors):
            fieldErrors = errors
            // Scrolls to it: the found cameras can push the fields off screen.
            focusedField = [.host, .port, .username].first { errors[$0] != nil }
        case .valid(let entry):
            guard store.add(entry, password: password) else {
                saveFailed = true
                return
            }
            dismiss()
        }
    }
}
