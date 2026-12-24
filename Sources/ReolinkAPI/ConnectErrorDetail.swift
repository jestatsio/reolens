import Foundation
import Network

/// Log-safe description of a failed connect request: which request it was, plus
/// the error domains and codes. `localizedDescription` alone ("The network
/// connection was lost.") can't tell a reset from a blocked or refused
/// connection; the underlying codes can. It can also name the camera's
/// address: for a certificate error it quotes the host.
///
/// Never include the failing URL (it carries the host and `token=`), response
/// bodies, or any other `userInfo` text. AGENTS.md §3, §11.
public enum ConnectErrorDetail {

    /// e.g. `Login over HTTP, 12 ms: NSURLErrorDomain -1005 caused by
    /// kCFErrorDomainCFNetwork -1005 (stream 1/54), path satisfied`
    public static func text(request: String, useHTTPS: Bool, elapsed: Duration, error: any Error) -> String {
        let milliseconds = Int(elapsed / Duration.milliseconds(1))
        return "\(request) over \(useHTTPS ? "HTTPS" : "HTTP"), \(milliseconds) ms: \(codes(for: error))"
    }

    /// For any log line about an error that a request to a camera can cause.
    public static func codes(for error: any Error) -> String {
        if let reolink = error as? ReolinkClientError {
            switch reolink {
            case .transport(let inner): return codes(for: inner)
            case .http(let status, _): return "HTTP status \(status)"
            case .loginFailed(let cgi): return "login rejected, rspCode \(cgi.map { String($0.rspCode) } ?? "none")"
            case .commandFailed(_, let cgi): return "command rejected, rspCode \(cgi.rspCode)"
            case .malformedResponse: return "malformed response"
            case .emptyResponse: return "empty response"
            case .notLoggedIn: return "not logged in"
            }
        }
        let chain = underlyingChain(of: error)
        let joined = chain.map { error -> String in
            var part = "\(error.domain) \(error.code)"
            // CFNetwork keeps the socket error here: stream domain 1 is POSIX,
            // so 1/54 is ECONNRESET and 1/61 is ECONNREFUSED.
            if let domain = error.userInfo["_kCFStreamErrorDomainKey"] as? Int,
               let code = error.userInfo["_kCFStreamErrorCodeKey"] as? Int {
                part += " (stream \(domain)/\(code))"
            }
            return part
        }.joined(separator: " caused by ")
        return joined + (networkPath(in: chain).map { ", path \(describe($0))" } ?? "")
    }

    /// Whether the OS blocked this request because the user hasn't allowed
    /// Reolens on the local network. macOS 15 added this permission; URLSession
    /// reports it as a plain "offline" error, so only the path tells them apart.
    public static func isLocalNetworkDenied(_ error: any Error) -> Bool {
        if let reolink = error as? ReolinkClientError, case .transport(let inner) = reolink {
            return isLocalNetworkDenied(inner)
        }
        guard let path = networkPath(in: underlyingChain(of: error)) else { return false }
        return nw_path_get_unsatisfied_reason(path) == nw_path_unsatisfied_reason_local_network_denied
    }

    /// The error followed by its `NSUnderlyingErrorKey` chain, outermost first.
    private static func underlyingChain(of error: any Error) -> [NSError] {
        var chain = [error as NSError]
        while chain.count < 5, let next = chain[chain.count - 1].userInfo[NSUnderlyingErrorKey] as? NSError {
            chain.append(next)
        }
        return chain
    }

    /// The network path URLSession attaches to the error. The key is
    /// undocumented, so treat a missing path as "unknown", never as a result.
    private static func networkPath(in chain: [NSError]) -> nw_path_t? {
        chain.lazy.compactMap { $0.userInfo["_NSURLErrorNWPathKey"] as? nw_path_t }.first
    }

    /// Status and reason only: a path's own description lists interfaces.
    private static func describe(_ path: nw_path_t) -> String {
        switch nw_path_get_status(path) {
        case nw_path_status_satisfied: return "satisfied"
        case nw_path_status_satisfiable: return "satisfiable"
        case nw_path_status_unsatisfied:
            let reason = nw_path_get_unsatisfied_reason(path)
            return reason == nw_path_unsatisfied_reason_local_network_denied
                ? "unsatisfied (local network denied)"
                : "unsatisfied (reason \(reason.rawValue))"
        default: return "invalid"
        }
    }
}
