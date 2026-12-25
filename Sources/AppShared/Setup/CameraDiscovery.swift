import Foundation
import Network
import OSLog
import Darwin
import ReolinkBaichuan

private let log = Logger(subsystem: "com.reolens.app", category: "discovery")

/// A Reolink device found by a scan.
public struct DiscoveredDevice: Identifiable, Hashable, Sendable {
    public var id: String { host }
    public let host: String
    /// Of the web API, or 9000 for a camera that has it turned off.
    public var port: Int
    /// The camera's own name, or else the one it announces with Bonjour.
    public var name: String?
    /// `"Hub"`, `"NVR"`, `"Camera"`, or `"Reolink"` if the type isn't known.
    public var kindHint: String
    /// What answered. `.baichuan` is only the protocol on port 9000, which newer
    /// firmware leaves on when it turns the web API off (GitHub #76). nil if the
    /// device only told its name.
    public var controlTransport: ControlTransport?

    /// It brings other cameras along.
    var isHub: Bool { kindHint == "Hub" || kindHint == "NVR" }
}

/// Looks for Reolink devices on this device's network, 192.168.1.1 to .254 for
/// example. Each address gets a request without a login on the ports of the web
/// API and of the Baichuan protocol, and is asked for its name.
public actor CameraDiscovery {
    public static let shared = CameraDiscovery()

    private let session: URLSession
    /// Self-signed-tolerant session used ONLY for the HTTPS:443 discovery
    /// probe. Newer Reolink firmware (3.1.0.x) ships with plain HTTP
    /// disabled and only HTTPS reachable, so an HTTP-only sweep can't see
    /// them. Discovery sends no credentials and only checks for a
    /// Reolink-shaped JSON envelope, so trusting the self-signed cert here
    /// leaks nothing — the authenticated connection still TOFU-pins via
    /// `PinningTLSDelegate` (AGENTS.md §3). GitHub #76.
    private let tlsTolerantSession: URLSession

    /// Cap on concurrent /24 probes. iOS / iPadOS get cranky with
    /// 254 simultaneous TCP setups (the OS rate-limits the network
    /// stack and Bonjour ends up starved on the same dispatch
    /// queue). 32 is a compromise: scans finish in ~3 s on a typical
    /// home network and Bonjour stays responsive. macOS could carry
    /// more but staying uniform across platforms keeps behavior
    /// predictable. AGENTS.md §1.
    public static let concurrentProbeLimit: Int = 32

    private init() {
        self.session = URLSession(configuration: Self.probeConfiguration())
        self.tlsTolerantSession = URLSession(
            configuration: Self.probeConfiguration(),
            delegate: AcceptAllTLSDelegate(),
            delegateQueue: nil
        )
    }

    /// Shared config for both probe sessions. 0.5.0 Theme E — tight probe
    /// timeouts. Reolink CGI on a reachable LAN responds in < 200 ms; 1 s
    /// is generous and gets a full sweep done well inside 3 s wall-clock.
    private static func probeConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.0
        config.timeoutIntervalForResource = 1.5
        config.httpMaximumConnectionsPerHost = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Disable cookies — pointless on a discovery scan.
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        return config
    }

    /// Reports the devices as they are found. Returns whether Reolens is allowed on
    /// the local network, `.pending` if the system didn't say in time.
    ///
    /// The first scan on a device brings up the system's question about that.
    /// Whatever is sent before the answer is lost, so this gives it 8 seconds, and
    /// `isFirst` the 3 of the Bonjour search on top.
    @MainActor
    public func scan(isFirst: Bool, report: @MainActor (CameraScan.Progress) -> Void) async -> LocalNetworkPermission.State {
        // A UI test must never search the network of whoever runs it. Not `.granted`: that would
        // be saved, and a later run without this setting would scan at once.
        guard !UserDefaults.standard.bool(forKey: "ReolensUITestMode") else { return .pending }
        let permission = await LocalNetworkPermission.check(timeoutSeconds: 8)
        guard permission != .denied, !Task.isCancelled else { return permission }
        guard let subnet = Self.primarySubnetPrefix() else {
            log.warning("Couldn't determine a usable /24 subnet — discovery skipped")
            return permission
        }
        // Addresses and names identify the user's network, so nothing here logs
        // them (AGENTS.md §11).
        log.info("Discovery scanning the local /24")
        await CameraScan(
            hosts: (1...254).map { "\(subnet).\($0)" },
            probe: { [session, tlsTolerantSession] in
                await Self.probe(ip: $0, httpSession: session, tlsSession: tlsTolerantSession)
            },
            bonjourNames: { await Self.bonjourIndex(duration: 3) },
            names: CameraNameLookup()
        ).run(bonjourFirst: isFirst, report: report)
        log.info("Discovery finished")
        return permission
    }

    /// Probe one IP for a Reolink control plane. Hits HTTP:80, HTTPS:443, and
    /// the Baichuan port (9000) concurrently and returns the best response —
    /// newer firmware (3.1.0.x, e.g. CX410) disables the HTTP/HTTPS CGI API and
    /// answers *only* on Baichuan, so a web-only sweep misses them entirely
    /// (GitHub #76). Racing the three keeps per-IP latency at one timeout
    /// rather than tripling it. `resolveDiscovery` picks the winner.
    private static func probe(
        ip: String,
        httpSession: URLSession,
        tlsSession: URLSession
    ) async -> DiscoveredDevice? {
        async let http = probeEndpoint(scheme: "http", host: ip, port: 80, session: httpSession)
        async let https = probeEndpoint(scheme: "https", host: ip, port: 443, session: tlsSession)
        async let baichuan = probeBaichuan(host: ip)
        let webHits = await [http, https].compactMap { $0 }
        return resolveDiscovery(host: ip, webHits: webHits, baichuanConfirmed: await baichuan)
    }

    /// The web API can do more than Baichuan, so it wins. GitHub #76.
    nonisolated static func resolveDiscovery(
        host: String,
        webHits: [DiscoveredDevice],
        baichuanConfirmed: Bool
    ) -> DiscoveredDevice? {
        if let web = webHits.first { return web }
        guard baichuanConfirmed else { return nil }
        return DiscoveredDevice(
            host: host,
            port: Int(BcConstants.defaultPort),
            kindHint: "Reolink",
            controlTransport: .baichuan
        )
    }

    /// Single-endpoint probe: GET the Reolink CGI on `scheme://host:port`
    /// and classify the response. Returns `nil` on any transport error or
    /// non-Reolink-looking reply. A `"cmd"` + `"rspCode"` envelope confirms
    /// Reolink even when the request is unauthenticated.
    private static func probeEndpoint(
        scheme: String,
        host: String,
        port: Int,
        session: URLSession
    ) async -> DiscoveredDevice? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        let isDefaultPort = (scheme == "http" && port == 80) || (scheme == "https" && port == 443)
        components.port = isDefaultPort ? nil : port
        components.path = "/cgi-bin/api.cgi"
        components.queryItems = [URLQueryItem(name: "cmd", value: "GetDevInfo")]
        guard let url = components.url else { return nil }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 1.5

        do {
            let (data, response) = try await session.data(for: req)
            let body = String(data: data, encoding: .utf8) ?? ""
            // Look for Reolink's CGI envelope shape. Even an auth-failed reply
            // includes `"cmd":"GetDevInfo"` and `"rspCode"` — that's enough.
            guard response is HTTPURLResponse, body.contains("\"cmd\""), body.contains("rspCode") else { return nil }
            return DiscoveredDevice(
                host: host,
                port: port,
                kindHint: Self.parseKindHint(body: body),
                controlTransport: scheme == "https" ? .https : .http
            )
        } catch {
            return nil
        }
    }

    // MARK: - Baichuan port-9000 probe (GitHub #76)

    /// Probe one IP for the Reolink Baichuan control plane on TCP :9000.
    /// Opens a connection, sends the credential-free legacy `LoginUpgrade`
    /// (phase 1 of the Baichuan handshake — empty body, no secrets), and
    /// confirms the device by the magic header on its reply. Returns `true`
    /// only on a genuine Baichuan reply, so an unrelated service that merely
    /// listens on 9000 isn't misreported as a camera. Bounded by a hard
    /// timeout so a silent host can't stall the sweep.
    private static func probeBaichuan(host: String, timeoutSeconds: Double = 1.5) async -> Bool {
        guard let port = NWEndpoint.Port(rawValue: BcConstants.defaultPort) else { return false }
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let box = ProbeOnceBox(cont)
            let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)

            // Hard deadline — NWConnection won't time out a silent host on its
            // own, so cancel it ourselves and report "not Baichuan". `box` only
            // resumes once, so a timeout that fires after a real reply is a
            // harmless no-op (nothing to cancel).
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds) {
                connection.cancel()
                box.finish(false)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    // Phase-1 handshake: legacy LoginUpgrade, empty body, no
                    // credentials. Reuses the wire types from ReolinkBaichuan
                    // so the probe frame stays in lockstep with the real client.
                    let header = BcHeader(
                        msgID: BcMessageID.login,
                        bodyLength: 0,
                        msgNum: 0,
                        responseCode: BcEncryptionLevel.fullAes.requestByte,
                        msgClass: BcConstants.classLegacy
                    )
                    connection.send(content: header.encode(), completion: .contentProcessed { _ in })
                    connection.receive(minimumIncompleteLength: 4, maximumLength: 256) { data, _, _, _ in
                        let confirmed = data.map(Self.isBaichuanReplyMagic) ?? false
                        connection.cancel()
                        box.finish(confirmed)
                    }
                case .failed, .cancelled:
                    box.finish(false)
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .utility))
        }
    }

    /// `true` if `data` begins with the Baichuan magic header (`0x0ABCDEF0`,
    /// or the `0x0FEDCBA0` flavor some binary replies use), little-endian on
    /// the wire. Pure + `nonisolated` so the wire check is unit-pinned without
    /// a socket. GitHub #76.
    nonisolated static func isBaichuanReplyMagic(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let first4 = Array(data.prefix(4))
        return first4 == [0xF0, 0xDE, 0xBC, 0x0A]    // 0x0ABCDEF0 (BcConstants.magicHeader)
            || first4 == [0xA0, 0xCB, 0xED, 0x0F]    // 0x0FEDCBA0 (BcConstants.magicHeaderRev)
    }

    /// Best-effort device-type label. Reolink's unauth JSON sometimes leaks
    /// the `type` field; otherwise we fall back to a generic bucket.
    private static func parseKindHint(body: String) -> String {
        if let range = body.range(of: "\"type\":\"") {
            let after = body[range.upperBound...]
            if let endQuote = after.firstIndex(of: "\"") {
                return BonjourCollector.kindHint(from: String(after[..<endQuote]))
            }
        }
        return "Reolink"
    }

    // MARK: - Bonjour / mDNS

    /// Browse the local network for all `_http._tcp` and `_rtsp._tcp` Bonjour
    /// advertisers, resolve each to an IPv4 address, and return a map of
    /// `host → service name`. The HTTP-probe path looks names up in this
    /// map after confirming a Reolink CGI envelope at the IP — so we never
    /// have to guess whether a service-name string contains a Reolink-y
    /// keyword (the user might have renamed the device to anything).
    private static func bonjourIndex(duration: TimeInterval) async -> [String: String] {
        await withCheckedContinuation { (cont: CheckedContinuation<[String: String], Never>) in
            let collector = BonjourCollector(continuation: cont)
            collector.startBrowses(serviceTypes: ["_http._tcp", "_rtsp._tcp"], duration: duration)
        }
    }
}

/// Internal helper: browses one or more Bonjour service types for a fixed
/// duration, resolves each result to an IPv4 host, and returns a
/// `host → advertised-service-name` map. Lives outside the actor because
/// `NWBrowser` callbacks fire on an arbitrary dispatch queue.
package final class BonjourCollector: @unchecked Sendable {
    private let continuation: CheckedContinuation<[String: String], Never>
    private var browsers: [NWBrowser] = []
    private var didFinish = false
    private let lock = NSLock()
    private var nameByHost: [String: String] = [:]
    private var resolving: [NWConnection] = []

    package init(continuation: CheckedContinuation<[String: String], Never>) {
        self.continuation = continuation
    }

    /// Start a browser per service type. We capture `self` STRONGLY in all
    /// closures — `bonjourIndex` returns immediately after calling this,
    /// so without a strong reference the collector would be deallocated
    /// and the timer would never fire `finish()`, hanging the scan.
    package func startBrowses(serviceTypes: [String], duration: TimeInterval) {
        for type in serviceTypes {
            let params = NWParameters()
            params.includePeerToPeer = false
            let browser = NWBrowser(
                for: .bonjourWithTXTRecord(type: type, domain: nil),
                using: params
            )
            browser.browseResultsChangedHandler = { results, _ in
                for r in results { self.consider(result: r, fromServiceType: type) }
            }
            browser.start(queue: .global(qos: .userInitiated))
            browsers.append(browser)
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + duration) {
            self.finish()
        }
    }

    /// Resolve every advertised service — no name filter. The caller will
    /// decide which IPs are interesting (from the HTTP-probe side) and
    /// look up names here for the matched ones. This dodges the problem
    /// of guessing whether a user-set device name contains a Reolink
    /// keyword (e.g. "Home Hub Pro", "Driveway").
    private func consider(result: NWBrowser.Result, fromServiceType: String) {
        guard case let .service(name, _, _, _) = result.endpoint else { return }
        let connection = NWConnection(to: result.endpoint, using: .tcp)
        lock.lock()
        resolving.append(connection)
        lock.unlock()
        connection.stateUpdateHandler = { state in
            if case .ready = state {
                if let host = Self.ipv4(from: connection.currentPath?.remoteEndpoint) {
                    self.record(host: host, name: name, type: fromServiceType)
                }
                connection.cancel()
            } else if case .failed = state {
                connection.cancel()
            }
        }
        connection.start(queue: .global(qos: .utility))
    }

    private static func ipv4(from endpoint: NWEndpoint?) -> String? {
        guard let endpoint else { return nil }
        if case let .hostPort(host: host, port: _) = endpoint {
            switch host {
            case .ipv4(let addr):
                let octets = withUnsafeBytes(of: addr.rawValue) { Array($0) }
                guard octets.count == 4 else { return nil }
                return "\(octets[0]).\(octets[1]).\(octets[2]).\(octets[3])"
            default:
                return nil
            }
        }
        return nil
    }

    /// Strip a trailing `-<hex/numeric serial>` so e.g.
    /// `"Home Hub Pro-EFA51F"` → `"Home Hub Pro"`. Conservative: only
    /// strips the suffix when it actually looks like a serial / MAC tail.
    package static func prettyName(from raw: String) -> String {
        var name = raw
        if let dash = name.lastIndex(of: "-") {
            let after = name[name.index(after: dash)...]
            let isSerial = after.allSatisfy { $0.isHexDigit || $0 == ":" }
            if isSerial, after.count >= 4 {
                name = String(name[..<dash])
            }
        }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    package static func kindHint(from name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("hub") { return "Hub" }
        if lower.contains("nvr") || lower.contains("rln") { return "NVR" }
        return "Camera"
    }

    private func record(host: String, name: String, type: String) {
        lock.lock()
        // First name wins. `_http._tcp` is generally the most descriptive
        // (it's the camera's web-UI advertisement). `_rtsp._tcp` names are
        // sometimes generic like "Reolink_NNN" — we keep them as a
        // backup only when nothing else is known.
        if nameByHost[host] == nil {
            nameByHost[host] = name
        }
        lock.unlock()
    }

    private func finish() {
        lock.lock()
        guard !didFinish else { lock.unlock(); return }
        didFinish = true
        let snapshot = nameByHost
        let connections = resolving
        resolving.removeAll()
        nameByHost.removeAll()
        lock.unlock()

        for b in browsers { b.cancel() }
        for c in connections { c.cancel() }
        continuation.resume(returning: snapshot)
    }
}

// MARK: - Local IP helpers (CameraDiscovery static)
public extension CameraDiscovery {

    /// Find the /24 prefix of the device's primary LAN interface — e.g.
    /// `"192.168.1"` for a host at `192.168.1.42`.
    ///
    /// Enumerates every up, non-loopback IPv4 interface and ranks them so
    /// the user's real Wi-Fi / Ethernet LAN wins over a secondary interface
    /// — a cellular `pdp_ip0` (carriers commonly NAT behind `10.x`), a VPN
    /// `utun*` tunnel, or a virtualization `bridge*` — any of which would
    /// otherwise send the scanner sweeping the wrong subnet and finding no
    /// cameras (GitHub #71). The previous implementation returned the first
    /// interface in `10.0.0.0/8` OR `192.168.0.0/16` it happened to see, so
    /// a 10.x VPN / cellular address enumerated ahead of the real LAN looked
    /// to users like a hardcoded `10.0.0` scan.
    static func primarySubnetPrefix() -> String? {
        selectPrimarySubnetPrefix(from: activeIPv4Interfaces())
    }
}

// MARK: - Subnet selection (pure, unit-tested)

extension CameraDiscovery {

    /// One up, non-loopback IPv4 interface address read from `getifaddrs`.
    /// Splitting the system read (`activeIPv4Interfaces`) from the choice
    /// (`selectPrimarySubnetPrefix`) keeps the ranking logic pure and
    /// testable without a live network stack.
    struct InterfaceAddress: Sendable, Equatable {
        let name: String
        let ipv4: String
    }

    /// Choose the /24 prefix of the interface most likely to be the user's
    /// real LAN. Pure + total: lower score wins, and ties resolve to the
    /// earlier interface (the primary `en0` on Apple platforms).
    static func selectPrimarySubnetPrefix(from interfaces: [InterfaceAddress]) -> String? {
        var best: (score: Int, prefix: String)?
        for iface in interfaces {
            guard isUsableLANAddress(iface.ipv4),
                  let prefix = subnetPrefix24(of: iface.ipv4) else { continue }
            // Interface class is the dominant signal; the IP range is a weak
            // tie-breaker (× 2 keeps class strictly ahead of range).
            let score = interfaceClassRank(name: iface.name) * 2
                + (isPrivateIPv4(iface.ipv4) ? 0 : 1)
            if best == nil || score < best!.score {
                best = (score, prefix)
            }
        }
        return best?.prefix
    }

    /// Relative trust that an interface name is the real LAN — lower is
    /// better. Mirrors Apple's BSD interface naming conventions.
    static func interfaceClassRank(name: String) -> Int {
        // Wi-Fi / Ethernet / Thunderbolt-bridge ethernet — the real LAN.
        if name.hasPrefix("en") || name.hasPrefix("eth") { return 0 }
        // Cellular, VPN tunnels, virtualization bridges, and Apple's
        // direct-link mesh: all legitimate interfaces that are almost
        // never where the user's cameras live.
        let secondaryPrefixes = [
            "pdp_ip",                                   // cellular (carrier 10.x NAT)
            "utun", "ipsec", "ppp", "tun", "tap", "gif", "stf", // VPN tunnels
            "bridge", "vmnet", "vnic", "vboxnet",       // virtualization
            "awdl", "llw"                               // Apple Wireless Direct / low-latency
        ]
        if secondaryPrefixes.contains(where: name.hasPrefix) { return 2 }
        return 1 // unknown — between the real LAN and the known-secondary set
    }

    /// `true` for an address we'd actually scan — excludes self-assigned
    /// link-local (`169.254/16`) and loopback (`127/8`).
    static func isUsableLANAddress(_ ipv4: String) -> Bool {
        !ipv4.hasPrefix("169.254.") && !ipv4.hasPrefix("127.")
    }

    /// RFC 1918 private space: `10/8`, `172.16/12`, `192.168/16`.
    static func isPrivateIPv4(_ ipv4: String) -> Bool {
        if ipv4.hasPrefix("192.168.") { return true }
        if ipv4.hasPrefix("10.") { return true }
        let parts = ipv4.split(separator: ".")
        if parts.count == 4, parts[0] == "172", let second = Int(parts[1]),
           (16...31).contains(second) {
            return true
        }
        return false
    }

    /// First three octets of a dotted-quad, or `nil` if it isn't one.
    static func subnetPrefix24(of ipv4: String) -> String? {
        let parts = ipv4.split(separator: ".")
        guard parts.count == 4, parts.allSatisfy({ UInt8($0) != nil }) else { return nil }
        return "\(parts[0]).\(parts[1]).\(parts[2])"
    }

    /// Read every up, non-loopback IPv4 interface from the live network
    /// stack. The pure `selectPrimarySubnetPrefix(from:)` does the ranking.
    private static func activeIPv4Interfaces() -> [InterfaceAddress] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(first) }

        var result: [InterfaceAddress] = []
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            defer { ptr = cur.pointee.ifa_next }
            let flags = Int32(cur.pointee.ifa_flags)
            guard let sa = cur.pointee.ifa_addr else { continue }
            guard sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }

            let name = String(cString: cur.pointee.ifa_name)

            var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let rc = getnameinfo(
                sa,
                socklen_t(MemoryLayout<sockaddr_in>.size),
                &hostBuf, socklen_t(hostBuf.count),
                nil, 0,
                NI_NUMERICHOST
            )
            guard rc == 0 else { continue }
            // Truncate at the null terminator getnameinfo writes; the tail
            // of `hostBuf` is uninitialized garbage we don't want to
            // interpret as part of the address. Swift 6 deprecated
            // `String(cString:)` for arrays in favor of slice + UTF8 decode.
            let nullTerminator = hostBuf.firstIndex(of: 0) ?? hostBuf.endIndex
            let ip = String(decoding: hostBuf[..<nullTerminator].map(UInt8.init), as: UTF8.self)
            result.append(InterfaceAddress(name: name, ipv4: ip))
        }
        return result
    }

    static func ipNumeric(_ ip: String) -> UInt32? {
        let parts = ip.split(separator: ".").compactMap { UInt32($0) }
        guard parts.count == 4 else { return nil }
        return (parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3]
    }
}

/// Resumes a `CheckedContinuation<Bool, Never>` exactly once, no matter how
/// many `NWConnection` callbacks (ready / receive / failed / timeout) race to
/// finish the Baichuan probe. Mirrors the `ContinuationBox` pattern in
/// `LANTransport`. GitHub #76.
private final class ProbeOnceBox: @unchecked Sendable {
    private var continuation: CheckedContinuation<Bool, Never>?
    private let lock = NSLock()
    init(_ cont: CheckedContinuation<Bool, Never>) { self.continuation = cont }
    func finish(_ value: Bool) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}

/// URLSession delegate that accepts any server certificate. Used ONLY by
/// the discovery sweep's HTTPS:443 probe — Reolink devices ship self-signed
/// certs, and discovery sends no credentials and only checks for a
/// Reolink-shaped JSON envelope, so trusting the cert here leaks nothing.
/// The authenticated camera connection uses `PinningTLSDelegate` (TOFU pin,
/// rejects mismatches) instead — AGENTS.md §3 still holds for every real
/// camera session. GitHub #76.
private final class AcceptAllTLSDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}
