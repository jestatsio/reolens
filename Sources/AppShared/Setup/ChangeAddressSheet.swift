import SwiftUI

/// Moves a saved camera to another address, for when the router gave it a new
/// one. Adding it again instead would cost its name, layout and alert settings,
/// and its password on every device.
struct ChangeAddressSheet: View {
    let entry: CameraEntry

    @Environment(\.dismiss) private var dismiss
    @Environment(CameraStore.self) private var store
    @State private var draft: CameraEntryDraft
    @State private var errors: [CameraEntryDraft.Field: String] = [:]
    @FocusState private var focusedField: CameraEntryDraft.Field?

    init(entry: CameraEntry) {
        self.entry = entry
        _draft = State(initialValue: CameraEntryDraft(entry))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    textField("Host or IP", text: $draft.host, field: .host)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                        .onChange(of: draft.host) { errors[.host] = nil }
                        .onSubmit(save)
                    error(.host)
                    textField("Port", text: $draft.port, field: .port)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                        .onChange(of: draft.port) { errors = [:] }
                        .onSubmit(save)
                    error(.port)
                    Toggle("Use HTTPS", isOn: $draft.useHTTPS)
                } header: {
                    Text(entry.displayName)
                } footer: {
                    Text("Its name, password and settings stay the same. Your other devices get the new address too.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Change Address")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(draft.isAddress(of: entry))
                }
            }
            .onAppear { focusedField = .host }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 300)
        #endif
    }

    /// The Mac shows the name in front of the field. iOS shows it only while the
    /// field is empty, and these are always filled in.
    private func textField(_ name: LocalizedStringKey, text: Binding<String>, field: CameraEntryDraft.Field) -> some View {
        #if os(iOS)
        LabeledContent(name) {
            TextField(name, text: text)
                .multilineTextAlignment(.trailing)
                .focused($focusedField, equals: field)
                .accessibilityLabel(name)
        }
        #else
        TextField(name, text: text)
            .focused($focusedField, equals: field)
        #endif
    }

    @ViewBuilder
    private func error(_ field: CameraEntryDraft.Field) -> some View {
        if let message = errors[field] {
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    private func save() {
        guard !draft.isAddress(of: entry) else { return }
        switch draft.validate(existing: store.cameras.filter { $0.id != entry.id }) {
        case .invalid(let found):
            errors = found
            focusedField = [.host, .port].first { found[$0] != nil }
        case .valid(let new):
            // If it can't be saved, the app says so once this is closed.
            store.changeAddress(of: entry.id, to: new)
            dismiss()
        }
    }
}
