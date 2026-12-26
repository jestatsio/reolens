import Foundation
import ReolinkAPI

/// Single source of truth for the user-facing wording of a camera connect /
/// transport failure. Folds what used to be three disagreeing mappers
/// (`CameraSession.connectionFailureMessage`, the inline auth string, and
/// `CameraSession+RecordingsLoader.friendlyTransportMessage`) into one pure,
/// `nonisolated` function so every surface shows the same message for the same
/// error.
///
/// Every returned string is **credential- and host-free** (AGENTS.md §3) — the
/// raw transport error is logged separately at `.public`; the user only ever
/// sees a sanitized, actionable sentence. GitHub #76.
public enum ConnectFailureMessage {

    /// The category of a connect failure, derived from the typed error. Reuses
    /// `CameraSession`'s canonical classifiers for the two cases the retry loop
    /// also keys on, so there's exactly one definition of each.
    enum Reason: Equatable {
        case refusedPort     // answered but refused the CGI port (web API off)
        case timedOut        // no answer in time (unreachable / wrong network)
        case hostNotFound    // no route / DNS failure (wrong IP or hostname)
        case tls             // HTTPS handshake / certificate failure
        case offline         // this device isn't on a usable network
        case localNetworkDenied // Local Network permission is off for Reolens
        case authRejected    // wrong username / password
        case accountLocked   // too many wrong passwords, waiting helps
        case tooManyLogins   // no session left for this app, waiting helps
        case cameraError(Int) // the camera answered with another error code
        case httpError(Int)  // the camera answered with another HTTP status
        case unreadable      // the camera's answer made no sense
        case generic         // anything else
    }

    static func classify(_ error: any Error) -> Reason {
        switch error as? ReolinkClientError {
        case .loginFailed(let reason?)?, .commandFailed(_, let reason)?:
            if reason.isAccountLocked { return .accountLocked }
            if reason.isTooManyLogins { return .tooManyLogins }
            if reason.rspCode == CGIErrorCode.accountNotActivated.rawValue { return .cameraError(reason.rspCode) }
            return reason.refusesLogin || reason.isLoginFailed ? .authRejected : .cameraError(reason.rspCode)
        case .http(let status, _)? where status != 401 && status != 403: return .httpError(status)
        case .malformedResponse?, .emptyResponse?, .loginFailed(nil)?: return .unreadable
        default: break
        }
        // Canonical classifiers (also drive the connect retry decision).
        if CameraSession.isAuthFailure(error) { return .authRejected }
        if CameraSession.suggestsClosedAPIPort(error) { return .refusedPort }

        if ConnectErrorDetail.isLocalNetworkDenied(error) { return .localNetworkDenied }

        // Unwrap a transport URLError, whether raw or wrapped by the CGI client.
        let urlError: URLError? = {
            if let urlError = error as? URLError { return urlError }
            if let reolink = error as? ReolinkClientError,
               case let .transport(inner) = reolink {
                return inner as? URLError
            }
            return nil
        }()
        guard let urlError else { return .generic }
        switch urlError.code {
        case .timedOut:
            return .timedOut
        case .cannotFindHost, .dnsLookupFailed:
            return .hostNotFound
        case .secureConnectionFailed, .serverCertificateUntrusted:
            return .tls
        case .notConnectedToInternet:
            return .offline
        default:
            return .generic
        }
    }

    /// The message to show for a failed connect. Pass `bothWebPortsRefused` when
    /// *both* HTTP and HTTPS were refused at the port (and the Baichuan fallback
    /// also failed to bring the session up) so the wording points at the web-API
    /// toggle and mentions the Baichuan retry instead of a single port.
    public static func text(for error: any Error, bothWebPortsRefused: Bool = false) -> String {
        text(for: classify(error), bothWebPortsRefused: bothWebPortsRefused)
    }

    /// For an error that may come from the camera or from this device, such as
    /// a full disk. The system's own text for a failed request can quote the
    /// camera's address, so those get a sentence from here.
    static func safeText(for error: any Error) -> String {
        isRequest(error) ? text(for: error) : error.localizedDescription
    }

    /// Whether a request to the camera failed, and not something on this device.
    static func isRequest(_ error: any Error) -> Bool {
        error is ReolinkClientError || ([error] + (error as NSError).underlyingErrors).contains { $0 is URLError }
    }

    /// Whether no answer came at all, so that the next request to this device would only wait
    /// as long again. Not for a refusal, or a request that was canceled.
    static func isUnreachable(_ error: any Error) -> Bool {
        var cause = error
        if case .transport(let inner)? = error as? ReolinkClientError { cause = inner }
        guard let failure = cause as? URLError else { return false }
        return failure.code != .cancelled
    }

    static func text(for reason: Reason, bothWebPortsRefused: Bool = false) -> String {
        if bothWebPortsRefused {
            return "Reolens couldn't reach this camera's web API on HTTP or HTTPS — it may be turned off, or the camera has a new address. To turn it on, open the Reolink app: Network → Advanced → Port Settings, enable HTTP/HTTPS, turn off Privacy Mode, then reconnect. (Reolens also tries the camera's local protocol port automatically.)"
        }
        switch reason {
        case .refusedPort:
            return "The camera refused the connection. If you recently updated its firmware, its HTTP/HTTPS API may be off — open the Reolink app, enable HTTP/HTTPS under Network → Advanced → Port Settings, turn off Privacy Mode, then try again."
        case .timedOut:
            return "Reolens couldn't reach the camera in time. Check that it's powered on and on the same Wi-Fi, then try again. If it is, your router may have given it a new address."
        case .hostNotFound:
            return "Reolens couldn't find the camera at that address. Check that the address is still right, then try again."
        case .tls:
            return "The camera's HTTPS certificate couldn't be verified — it may have changed. Remove and re-add the camera to trust the new certificate."
        case .offline:
            return "Your device isn't on the camera's network. Reconnect to the same Wi-Fi, then try again."
        case .localNetworkDenied:
            return "Reolens isn't allowed on your local network. Turn it on under Privacy & Security → Local Network in your system settings, then try again."
        case .authRejected:
            return "The camera rejected the saved password. Update it in Settings → Cameras."
        // The live tiles offer a new password for a reason with "auth" or
        // "password" in it, so these two do without both words.
        case .accountLocked:
            return "The camera has locked this account after too many failed logins. Wait a few minutes before you try again."
        case .tooManyLogins:
            return "Too many apps or devices are signed in to this camera. Close some of them or wait a few minutes, then try again."
        case .cameraError(let code):
            guard let text = CGIErrorCode(rawValue: code)?.description else {
                return "The camera reported a problem (error \(code))."
            }
            return "The camera reported a problem: \(text) (error \(code))."
        case .httpError(let status):
            return "The camera reported a problem (HTTP \(status))."
        case .unreadable:
            return "Couldn't read the camera's response. The camera firmware may have changed — please report this."
        case .generic:
            return "Couldn't reach the camera. Check that it's powered on and on the same network, then try again."
        }
    }
}
