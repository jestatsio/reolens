import Foundation

public struct CameraCredentials: Sendable, Hashable, Codable {
    public let host: String
    public let port: Int
    public let username: String
    public let password: String
    public let useHTTPS: Bool

    public init(host: String, port: Int = 80, username: String, password: String, useHTTPS: Bool = false) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.useHTTPS = useHTTPS
    }

    public var baseURL: URL {
        let scheme = useHTTPS ? "https" : "http"
        let (name, typedPort) = address
        let standard = useHTTPS ? 443 : 80
        let usedPort = port == standard ? typedPort ?? port : port
        let portSuffix = usedPort == standard ? "" : ":\(usedPort)"
        return URL(string: "\(scheme)://\(name)\(portSuffix)") ?? Self.nowhere
    }

    /// `host`, ready for a URL. The form refuses an address with a port, a path
    /// or an IPv6 address without brackets, but older versions saved them.
    var address: (name: String, typedPort: Int?) {
        let host = String(host.prefix { !"/?#".contains($0) })
        if host.hasPrefix("[") {
            guard let end = host.lastIndex(of: "]") else { return (host, nil) }
            let rest = host[host.index(after: end)...]
            return (String(host[...end]), Int(rest.dropFirst()))
        }
        let parts = host.split(separator: ":", omittingEmptySubsequences: false)
        switch parts.count {
        case 1: return (host, nil)
        case 2: return (String(parts[0]), Int(parts[1]))
        default: return ("[\(host)]", nil)
        }
    }

    /// `host` for a connection without a URL: no port, path or brackets.
    public var hostName: String {
        address.name.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    }

    /// For an address that no URL can hold. Nothing answers there, so the
    /// camera shows as not reachable.
    static let nowhere = URL(string: "http://127.0.0.1:1")!

    public var cgiURL: URL {
        baseURL.appendingPathComponent("cgi-bin/api.cgi")
    }
}

public struct Token: Sendable, Hashable, Codable {
    public let name: String
    public let issuedAt: Date
    public let leaseTime: TimeInterval

    public var expiresAt: Date { issuedAt.addingTimeInterval(leaseTime) }

    public func isExpiring(within slack: TimeInterval = 60) -> Bool {
        Date().addingTimeInterval(slack) >= expiresAt
    }
}

public enum StreamKind: String, Sendable, CaseIterable, Codable {
    case main, sub, ext
}

public enum VideoCodec: String, Sendable, Codable {
    case h264, h265
}
