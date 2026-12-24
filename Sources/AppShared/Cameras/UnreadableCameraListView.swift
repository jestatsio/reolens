import SwiftUI

/// Shown in place of "add your first camera" while `CameraStore.camerasAreMissing`.
public struct UnreadableCameraListView: View {
    nonisolated static let message = "Your cameras are still there, but the list can't be read right now."

    @Environment(CameraStore.self) private var store

    public init() {}

    public var body: some View {
        ContentUnavailableView {
            Label("Camera List Unavailable", systemImage: "exclamationmark.icloud")
        } description: {
            Text(Self.message)
        } actions: {
            Button("Try Again") { store.reloadFromStorageIfChanged() }
                .buttonStyle(.borderedProminent)
        }
    }
}

public extension View {
    /// Says that a change to the camera list couldn't be saved.
    func cameraListSaveAlert(isPresented: Binding<Bool>) -> some View {
        alert("Couldn't save the camera list", isPresented: isPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Nothing was changed. Try again in a moment.")
        }
    }

    /// The same for changes the store undid. Goes on the window's root and on
    /// each view that covers it. Only the one on top shows the alert: from
    /// underneath, it would close a full-screen camera.
    func cameraListSaveAlert(for store: CameraStore) -> some View {
        modifier(StoreSaveAlert(store: store))
    }
}

private struct StoreSaveAlert: ViewModifier {
    @Bindable var store: CameraStore
    @State private var isCovered = false
    @Environment(\.coversSaveAlert) private var coversTheOneBelow

    func body(content: Content) -> some View {
        content
            .environment(\.coversSaveAlert, $isCovered)
            .cameraListSaveAlert(isPresented: isCovered ? .constant(false) : $store.listSaveFailed)
            .onAppear { coversTheOneBelow?.wrappedValue = true }
            .onDisappear { coversTheOneBelow?.wrappedValue = false }
    }
}

private extension EnvironmentValues {
    @Entry var coversSaveAlert: Binding<Bool>?
}
