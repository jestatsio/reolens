import SwiftUI

public extension View {
    /// The questions and messages that can come up in any section. Goes on the
    /// root of the main window.
    func reolensAppSheets() -> some View { modifier(AppSheets()) }
}

extension View {
    /// Goes on the root of each window where a password can be entered.
    func passwordSaveAlert(for store: CameraStore) -> some View {
        alert(
            "Couldn't save password",
            isPresented: Binding(
                get: { store.passwordSaveError != nil },
                set: { if !$0 { store.passwordSaveError = nil } }
            ),
            presenting: store.passwordSaveError
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: {
            Text($0.message)
        }
    }
}

private struct AppSheets: ViewModifier {
    @Environment(CameraStore.self) private var store

    func body(content: Content) -> some View {
        @Bindable var store = store
        content
            // Here, so it can't be missed: a changed certificate always needs
            // the person's consent (AGENTS.md, section 3).
            .sheet(item: $store.pendingTrustChange) { TrustChangedSheet(request: $0) }
            // After a tap on the daily summary's notification.
            .sheet(item: Binding(
                get: { store.pendingDigestDay.map(DigestDay.init) },
                set: { store.pendingDigestDay = $0?.day }
            )) { DigestDetailView(requestedDay: $0.day) }
            .passwordSaveAlert(for: store)
            .cameraListSaveAlert(for: store)
    }
}

private struct DigestDay: Identifiable {
    let day: Date
    var id: Date { day }
}
