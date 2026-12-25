#if os(macOS)
import Foundation
import Observation
import AppShared
import ReolensServer
import os

/// 0.9.0 — macOS lifecycle shell for the opt-in Local HTTP API.
///
/// Mirrors `HubController`: a thin `@MainActor` coordinator that brings the
/// `ReolensAPIServer` up/down based on `AppPreferences.runLocalAPI`, injecting
/// the in-process `LiveCameraAPI` and the device-local bearer token. The server
/// listens on this Mac only, or on the LAN when the user turns that off, and
/// rejects non-LAN peers (AGENTS.md §5 — opt-in, LAN-local, no cloud).
///
/// macOS-only by intent (AGENTS.md §1 carve-out): iPhone/iPad can't hold a
/// persistent background listener, exactly like the Hub. The contract
/// (`ReolensCore`) and adapter (`LiveCameraAPI`) ship everywhere; only the
/// persistent host is macOS-first.
@MainActor
@Observable
final class LocalAPIController {
    static let shared = LocalAPIController()

    private var server: ReolensAPIServer?
    /// The API is on, but its server couldn't start.
    private(set) var startFailed = false
    private let log = Logger(subsystem: "com.reolens.Reolens", category: "LocalAPI")

    private init() {}

    /// Whether the server is currently up.
    var isRunning: Bool { server != nil }

    /// Called at launch. Starts the server if this Mac has the API enabled, so
    /// it comes up even when relaunched at login with no window yet.
    func syncFromDefaults(store: CameraStore) {
        guard AppPreferences.runLocalAPIIsOn else { return }
        log.info("Local API enabled on this Mac — starting server")
        start(store: store)
    }

    /// Apply the user's "Enable the Local API" toggle.
    func setEnabled(_ enabled: Bool, store: CameraStore) {
        store.preferences.runLocalAPI = enabled
        if enabled {
            start(store: store)
        } else {
            stop()
        }
    }

    /// Apply the user's "This Mac only" toggle.
    func setThisMacOnly(_ thisMacOnly: Bool, store: CameraStore) {
        store.preferences.localAPIThisMacOnly = thisMacOnly
        restart(store: store)
    }

    /// Apply the user's "Also allow recordings" toggle.
    func setSnapshotTokenRecordings(_ allowed: Bool, store: CameraStore) {
        store.preferences.localAPISnapshotTokenRecordings = allowed
        restart(store: store)
    }

    /// Restart to pick up a regenerated token or a changed port, scope or permission.
    func restart(store: CameraStore) {
        guard isRunning || startFailed else { return }
        stop()
        start(store: store)
    }

    private func start(store: CameraStore) {
        guard server == nil else { return }
        startFailed = false
        // Refuse to start without a bearer token. The gateway is fail-closed
        // anyway (a nil token rejects every protected route), but not starting
        // at all is clearer and avoids an open-looking listener (review C1).
        guard let token = LocalAPITokenStore.ensure() else {
            log.error("Local API: could not obtain a bearer token from the Keychain — not starting")
            startFailed = true
            return
        }
        let port = UInt16(exactly: store.preferences.localAPIPort) ?? 8443
        let server = ReolensAPIServer(
            api: LiveCameraAPI(store: store),
            token: token,
            snapshotToken: LocalAPITokenStore.ensure(.snapshotOnly),
            snapshotTokenReadsRecordings: store.preferences.localAPISnapshotTokenRecordings,
            config: ServerConfig(port: port, bindScope: store.preferences.localAPIThisMacOnly ? .loopback : .lan)
        )
        self.server = server
        Task {
            do {
                try await server.start()
                // Stopped or replaced while starting: don't leave it listening.
                guard self.server === server else { return server.stop() }
                log.info("Local API listening on port \(port, privacy: .public)")
            } catch {
                // Most likely cause: the running build lacks the
                // `com.apple.security.network.server` entitlement, or the port
                // is already in use. Surface in the log and clear the handle so
                // the toggle can be retried.
                self.log.error("Local API failed to start: \(String(describing: error), privacy: .public)")
                if self.server === server {
                    self.server = nil
                    self.startFailed = true
                }
            }
        }
    }

    func stop() {
        server?.stop()
        server = nil
        startFailed = false
    }
}
#endif
