import Foundation
import ReolinkAPI
import Synchronization

/// Signs in to a camera that isn't saved yet, to find out whether the password
/// is right and how the camera is reached. Signs out again. Keeps nothing.
@MainActor
struct CameraLoginCheck {
    enum Result: Equatable {
        /// With the port, connection type and certificate that worked, and the
        /// name the camera has in its settings.
        case worked(CameraEntry, name: String?)
        case failed(ConnectFailureMessage.Reason)
    }

    /// Tests replace this.
    var makeSession: @MainActor (CameraEntry, CameraCredentials, TLSPinningPolicy) -> CameraSession = {
        CameraSession(entry: $0, credentials: $1, tlsPolicy: $2)
    }

    /// nil if its task was canceled.
    func run(_ entry: CameraEntry, password: String) async -> Result? {
        let certificate = Certificate()
        let session = makeSession(
            entry,
            CameraCredentials(
                host: entry.host, port: entry.port, username: entry.username,
                password: password, useHTTPS: entry.useHTTPS
            ),
            // The first one is trusted, as it is for a saved camera.
            TLSPinningPolicy(expectedFingerprint: nil, onObserved: { certificate.note($0) }, onMismatch: { _, _ in })
        )
        session.onlyChecksLogin = true
        await withTaskCancellationHandler {
            // One try, because cameras lock the account after a few wrong passwords.
            await session.connect(policy: ConnectRetryPolicy(maxAttempts: 1))
        } onCancel: {
            Task { @MainActor in await session.disconnect() }
        }

        // Signing out forgets all of this.
        var learned = entry
        if session.usingBaichuanControl {
            learned.controlTransport = .baichuan
        } else {
            let used = session.streamURLs.credentials
            learned.port = used.port
            learned.useHTTPS = used.useHTTPS
            learned.controlTransport = used.useHTTPS ? .https : .http
        }
        learned.tlsFingerprint = learned.useHTTPS ? certificate.first : nil
        let name = session.deviceInfo?.name.flatMap(CameraNameAnswer.clean)
        let isConnected = session.status == .connected
        let failure = session.failure

        // In a task of its own, or signing out would be canceled with this one.
        await Task { await session.disconnect() }.value
        guard !Task.isCancelled else { return nil }
        return isConnected ? .worked(learned, name: name) : .failed(failure ?? .generic)
    }

    private final class Certificate: Sendable {
        private let fingerprint = Mutex<String?>(nil)
        var first: String? { fingerprint.withLock { $0 } }
        func note(_ new: String) { fingerprint.withLock { $0 = $0 ?? new } }
    }
}

extension ConnectFailureMessage.Reason {
    /// Nothing answered, so the camera may be switched off or on another network.
    var isUnreachable: Bool {
        switch self {
        case .refusedPort, .timedOut, .hostNotFound, .offline, .localNetworkDenied, .generic: true
        case .authRejected, .accountLocked, .tooManyLogins, .tls, .cameraError, .httpError, .unreadable: false
        }
    }

    /// What to do about it, or what to tell support. Nil when `shortText` says it all, or
    /// when the longer text is about a camera that is in the list already.
    var details: String? {
        switch self {
        case .refusedPort, .timedOut, .cameraError, .httpError, .unreadable: ConnectFailureMessage.text(for: self)
        case .hostNotFound, .tls, .offline, .localNetworkDenied, .authRejected, .accountLocked, .tooManyLogins, .generic: nil
        }
    }

    /// For the row of a camera that is being added.
    var shortText: String {
        switch self {
        case .authRejected: "Wrong password"
        case .accountLocked: "Locked after too many wrong passwords. Wait a few minutes."
        case .tooManyLogins: "Too many apps are signed in. Wait a few minutes."
        case .refusedPort, .timedOut, .generic: "Can't reach the camera"
        case .hostNotFound: "No camera at this address"
        case .offline: "This device isn't on the network"
        case .localNetworkDenied: "Reolens isn't allowed on your local network"
        case .tls: "The camera's secure connection doesn't work"
        case .cameraError, .httpError, .unreadable: "The camera reported a problem"
        }
    }
}
