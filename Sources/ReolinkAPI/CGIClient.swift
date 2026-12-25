import Foundation
import CryptoKit
import OSLog
import Synchronization

private let log = Logger(subsystem: "com.reolens.api", category: "cgi")

public enum ReolinkClientError: Error, CustomStringConvertible {
    case transport(any Error)
    case malformedResponse(String)
    case http(status: Int, body: String?)
    case loginFailed(CGIError?)
    case notLoggedIn
    case commandFailed(cmd: String, error: CGIError)
    case emptyResponse

    public var description: String {
        switch self {
        // Codes only: a URLError prints its URL, with the address and the token.
        case .transport(let e): return "Transport error: \(ConnectErrorDetail.codes(for: e))"
        case .malformedResponse(let s): return "Malformed response: \(s)"
        case .http(let status, _): return "HTTP \(status)"
        case .loginFailed(let e): return "Login failed: \(e?.description ?? "unknown")"
        case .notLoggedIn: return "Not logged in"
        case .commandFailed(let cmd, let e): return "Command \(cmd) failed: \(e.description)"
        case .emptyResponse: return "Empty response"
        }
    }

    /// The camera refuses the account or its password. See `CGIError.refusesLogin`.
    public var refusesLogin: Bool {
        switch self {
        case .loginFailed(let error?), .commandFailed(_, let error): return error.refusesLogin
        case .http(let status, _): return status == 401 || status == 403
        default: return false
        }
    }
}

/// An actor-isolated client for one Reolink device (camera or NVR).
/// Manages a single token lease and serializes login/refresh to avoid the device's
/// notoriously tight session caps.
public actor CGIClient {

    public let credentials: CameraCredentials
    private let urlSession: URLSession
    private let now: @Sendable () -> ContinuousClock.Instant
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var token: Token?
    private var loginTask: Task<Token, any Error>?
    private var loginFailedOnce = false
    /// How long a refused password rests. A camera whose lock has run out takes it
    /// again, and a hub that restarts refuses right ones for a minute or two. So the
    /// first rest is short, and alerts come back by themselves.
    private static let firstRest: Duration = .seconds(300)
    private static let laterRest: Duration = .seconds(3600)
    private var refusal: (error: ReolinkClientError, until: ContinuousClock.Instant)?
    /// Since the last login that worked.
    private var refusedBefore = false
    /// Set while a refused password rests. Until then `login()` fails without
    /// asking the camera, so nothing in the background locks the account.
    public var loginRefusal: ReolinkClientError? {
        guard let refusal, now() < refusal.until else { return nil }
        return refusal.error
    }
    /// When a session may connect again by itself: after the rest, or after five
    /// minutes when the camera didn't answer and no password rests.
    public var reconnectDelay: Duration {
        let rest = refusal.map { $0.until - now() } ?? .zero
        return rest > .zero ? rest : Self.firstRest
    }
    /// After a new login failed that wasn't needed yet. Two in a row could end a
    /// session that still works.
    private var earlyLoginRests: ContinuousClock.Instant?
    /// When the login that an early one replaced runs out on the camera.
    private var replacedLoginEnds: Date?
    private var turnTaken = false
    private var turnWaiters: [CheckedContinuation<Void, any Error>] = []
    private var transportBusy = false
    private var transportWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        credentials: CameraCredentials,
        urlSession: URLSession? = nil,
        tlsPolicy: TLSPinningPolicy = .alwaysAccept,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.credentials = credentials
        self.now = now
        if let urlSession {
            self.urlSession = urlSession
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 30
            config.waitsForConnectivity = false
            config.httpMaximumConnectionsPerHost = 4
            // Self-signed cert pinning. The policy records the
            // fingerprint on first connection and rejects mismatches
            // on every subsequent connection (AGENTS.md §3 hard
            // block). Plain HTTP cameras skip this entirely — the
            // delegate is only consulted on TLS handshakes.
            self.urlSession = URLSession(
                configuration: config,
                delegate: PinningTLSDelegate(policy: tlsPolicy),
                delegateQueue: nil
            )
        }
        let enc = JSONEncoder()
        enc.outputFormatting = []
        self.encoder = enc
        self.decoder = JSONDecoder()
    }

    public var currentToken: Token? { token }
    /// For tests: a login of any age.
    func setToken(_ token: Token) { self.token = token }

    public func login() async throws -> Token {
        if let token, !token.isExpiring() {
            return token
        }
        // One that ran out is no login, and `currentToken` must not say so.
        token = nil
        return try await newLogin()
    }

    /// A login that lasts at least `duration`, for an address that is used that
    /// long, such as a recording's. If the camera gives shorter ones, one that is
    /// less than ten minutes old is enough, or has half its time left. The one
    /// before stays open on the camera until it runs out, because others may still
    /// use it. If there is no new one, it has to do, for the next five minutes too.
    public func login(lasting duration: TimeInterval) async throws -> Token {
        let current = try await login()
        // Not again while the replaced one is open: a camera allows only a few logins.
        let isOneOpen = replacedLoginEnds.map { Date() < $0 } ?? false
        let enough = min(duration, isOneOpen ? current.leaseTime / 2 : max(current.leaseTime / 2, current.leaseTime - 600))
        guard current.isExpiring(within: enough), earlyLoginRests.map({ now() >= $0 }) ?? true else { return current }
        do {
            let new = try await newLogin()
            replacedLoginEnds = current.expiresAt
            return new
        } catch {
            try Task.checkCancellation()
            earlyLoginRests = now() + Self.firstRest
            return current
        }
    }

    private func newLogin() async throws -> Token {
        if let loginRefusal { throw loginRefusal }
        if let existing = loginTask {
            return try await existing.value
        }
        let task = Task<Token, any Error> { [credentials] in
            do {
                let cmd = Commands.login(username: credentials.username, password: credentials.password)
                let raw = try await self.postRaw(commands: [AnyEncodable(cmd)], token: nil)
                let responses = try self.decodeAny(raw, as: LoginResult.self)
                guard let first = responses.first else { throw ReolinkClientError.emptyResponse }
                if let err = first.error { throw ReolinkClientError.loginFailed(err) }
                guard let value = first.value else { throw ReolinkClientError.loginFailed(nil) }
                let issued = Date()
                let token = Token(name: value.Token.name, issuedAt: issued, leaseTime: TimeInterval(value.Token.leaseTime))
                self.loginWorked()
                return token
            } catch let error as ReolinkClientError {
                self.noteFailedLogin(error)
                throw error
            }
        }
        loginTask = task
        defer { loginTask = nil }
        let t = try await task.value
        self.token = t
        return t
    }

    /// Decides when to stop: at once when the camera refuses the password, and
    /// at the second "login failed" since the last login that worked. One more
    /// try is fair, because a hub that is starting up refuses right passwords.
    /// The login after a rest doesn't get that second try.
    private func noteFailedLogin(_ error: ReolinkClientError) {
        if error.refusesLogin {
            refuseLogins(error)
        } else if case .loginFailed(let reason?) = error, reason.isLoginFailed {
            if loginFailedOnce { refuseLogins(error) }
            loginFailedOnce = true
        }
    }

    /// The default is for a camera that refused the same password over Baichuan.
    public func refuseLogins(_ error: ReolinkClientError = .http(status: 401, body: nil)) {
        refusal = (error, now() + (refusedBefore ? Self.laterRest : Self.firstRest))
        refusedBefore = true
        loginFailedOnce = true
    }

    /// For a person who asks for another try. If that is refused too, the
    /// password still rests for an hour.
    public func forgetLoginRefusal() {
        refusal = nil
        loginFailedOnce = false
    }

    /// Also for a login over Baichuan.
    public func loginWorked() {
        forgetLoginRefusal()
        refusedBefore = false
    }

    public func logout() async {
        guard token != nil else { return }
        do {
            try await waitForTurn()
            defer { endTurn() }
            // Straight to the camera: `send` could log in just to log out.
            if let token, !token.isExpiring() {
                _ = try await postRaw(commands: [AnyEncodable(Commands.logout())], token: token.name)
            }
            token = nil
        } catch {
            // Best-effort: the camera will GC the session on its own once
            // the lease expires, so a network/credential blip here isn't
            // user-visible. We log it so a regression that breaks logout
            // for every call doesn't disappear silently (0.5.0 hardening
            // pass: replace try? swallows with logged catches).
            log.notice("Logout best-effort send failed: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
        }
        token = nil
    }

    /// Send a single command, decoding the value as `T`.
    public func send<P: Encodable & Sendable, T: Decodable & Sendable>(
        _ command: CGICommand<P>,
        as: T.Type
    ) async throws -> T {
        let responses: [CGIResponse<T>] = try await sendBatch([command])
        guard let response = responses.first else { throw ReolinkClientError.emptyResponse }
        if let err = response.error { throw ReolinkClientError.commandFailed(cmd: command.cmd, error: err) }
        guard let value = response.value else { throw ReolinkClientError.emptyResponse }
        return value
    }

    /// Send a single command without decoding the value.
    public func sendIgnoringValue<P: Encodable & Sendable>(_ command: CGICommand<P>) async throws {
        let responses: [CGIResponse<EmptyResult>] = try await sendBatch([command])
        guard let response = responses.first else { throw ReolinkClientError.emptyResponse }
        if let err = response.error {
            throw ReolinkClientError.commandFailed(cmd: command.cmd, error: err)
        }
    }

    /// Fetch a JPEG snapshot for `channel` over this session's pinned
    /// transport, authenticated with the current login token.
    ///
    /// Returns the raw image bytes (typically `image/jpeg`). This is the
    /// fetch path behind the Reolens API's `snapshot` endpoint; the live UI
    /// uses the preview cache instead. The snapshot GET goes straight to the
    /// device's `cmd=Snap` URL using the same TLS-pinned `URLSession` as the
    /// CGI control plane, so self-signed-cert pinning (AGENTS.md §3) applies
    /// identically.
    public func snapshotData(channel: Int) async throws -> Data {
        let activeToken = try await login()
        do {
            return try await fetchSnapshot(channel: channel, token: activeToken)
        } catch ReolinkClientError.commandFailed(_, let error) where error.asksForLogin {
            dropToken(activeToken)
            return try await fetchSnapshot(channel: channel, token: login())
        }
    }

    private func fetchSnapshot(channel: Int, token: Token) async throws -> Data {
        let url = StreamURLs(credentials: credentials).snapshot(channel: channel, token: token.name)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: request)
        } catch {
            throw ReolinkClientError.transport(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw ReolinkClientError.malformedResponse("non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ReolinkClientError.http(status: http.statusCode, body: nil)
        }
        guard data.isJPEG else {
            // Cameras answer a refused request with HTTP 200 and the error as text.
            guard let error = try decodeAny(data, as: EmptyResult.self).first?.error else {
                throw ReolinkClientError.malformedResponse("not a picture")
            }
            throw ReolinkClientError.commandFailed(cmd: "Snap", error: error)
        }
        return data
    }

    /// Send a single command and return the raw response body bytes. Useful for
    /// diagnostics when the typed model doesn't match a particular firmware's
    /// JSON shape — you can inspect/log the actual fields.
    ///
    /// 0.5.0: now mirrors `sendBatchRetrying` — if the response envelope
    /// says the login was dropped we drop the cached token and retry
    /// once. Before this fix, a stale token caused
    /// `RecordingsView.reload()` to surface "Empty response from camera"
    /// because the typed decode of the error envelope returned a `nil`
    /// `value` field and the caller had no idea why.
    ///
    /// Also adds a single-shot retry on `URLError`-class transport
    /// failures (timeout, connection reset, network unreachable) with a
    /// short backoff. Reolink hubs occasionally drop one request under
    /// load and the next one succeeds; one transparent retry keeps the
    /// recordings list robust without bouncing the whole reconnect path.
    public func sendCapturingRaw<P: Encodable & Sendable>(_ command: CGICommand<P>) async throws -> Data {
        let commands = [AnyEncodable(command)]
        var attempt = 0
        while true {
            attempt += 1
            // Back off between turns, so the next request isn't held up.
            if attempt > 1 { try await Task.sleep(for: .milliseconds(300)) }
            try await waitForTurn()
            defer { endTurn() }
            let activeToken = try await loginInTurn()
            let data: Data
            do {
                data = try await postRaw(commands: commands, token: activeToken.name)
            } catch let urlError as URLError where Self.isTransientTransportError(urlError) && attempt == 1 {
                log.notice("sendCapturingRaw transient \(urlError.code.rawValue); one retry after 300 ms")
                continue
            }
            if attempt == 1, responseSignalsLoginRequired(data) {
                log.notice("sendCapturingRaw response indicates a dropped login; dropping token and retrying once")
                dropToken(activeToken)
                return try await postRaw(commands: commands, token: loginInTurn().name)
            }
            return data
        }
    }

    /// Whether a raw response says the login was dropped. Stays lenient:
    /// a parse failure here means "don't retry," which keeps behavior
    /// conservative.
    func responseSignalsLoginRequired(_ data: Data) -> Bool {
        // safe: see above.
        guard let responses = try? decodeAny(data, as: EmptyResult.self) else { return false }
        return responses.contains { $0.error?.asksForLogin == true }
    }

    /// Unless a request beside this one has logged in again already.
    private func dropToken(_ refused: Token) {
        if token?.name == refused.name { token = nil }
    }

    private static func isTransientTransportError(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut, .networkConnectionLost, .notConnectedToInternet,
             .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
             .secureConnectionFailed:
            return true
        default:
            return false
        }
    }

    /// Send a batch of homogeneous commands and decode each value as `T`.
    public func sendBatch<P: Encodable & Sendable, T: Decodable & Sendable>(
        _ commands: [CGICommand<P>]
    ) async throws -> [CGIResponse<T>] {
        try await waitForTurn()
        defer { endTurn() }
        return try await sendBatchRetrying(commands: commands.map { AnyEncodable($0) }, valueType: T.self)
    }

    private func sendBatchRetrying<T: Decodable & Sendable>(
        commands: [AnyEncodable],
        valueType: T.Type,
        attempt: Int = 0
    ) async throws -> [CGIResponse<T>] {
        let activeToken = try await loginInTurn()
        let raw = try await postRaw(commands: commands, token: activeToken.name)
        let responses = try decodeAny(raw, as: T.self)
        // If any response says the login was dropped, drop the token and retry once.
        if attempt == 0, responses.contains(where: { $0.error?.asksForLogin == true }) {
            dropToken(activeToken)
            return try await sendBatchRetrying(commands: commands, valueType: T.self, attempt: 1)
        }
        return responses
    }

    /// Requests take turns, first come, first served. A turn lasts through
    /// logging in, sending, and one retry after a refused token, so a "stop"
    /// can't reach the camera before its "move". `login()` stays outside this
    /// line: a snapshot waits for the login, not for the requests ahead of it.
    /// Never call this during a turn, which would wait for itself.
    private func waitForTurn() async throws {
        try Task.checkCancellation()
        if turnTaken {
            try await withCheckedThrowingContinuation { turnWaiters.append($0) }
        }
        turnTaken = true
    }

    private func endTurn() {
        if turnWaiters.isEmpty {
            turnTaken = false
        } else {
            turnWaiters.removeFirst().resume()
        }
    }

    /// `login()` for the request whose turn it is. Every waiting request needs
    /// the same login, so a failure fails them all: a wrong password costs one
    /// attempt and a dead camera one timeout, not one per request.
    private func loginInTurn() async throws -> Token {
        try Task.checkCancellation()
        do {
            return try await login()
        } catch {
            let waiters = turnWaiters
            turnWaiters = []
            for waiter in waiters { waiter.resume(throwing: error) }
            throw error
        }
    }

    private func postRaw(commands: [AnyEncodable], token: String?) async throws -> Data {
        try Task.checkCancellation()
        await acquireTransportSlot()
        defer { releaseTransportSlot() }
        try Task.checkCancellation()

        var url = credentials.cgiURL
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        var query = [URLQueryItem(name: "cmd", value: commands.first?.command)]
        if let token {
            query.append(URLQueryItem(name: "token", value: token))
        }
        components.queryItems = query
        url = components.url ?? url

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try encoder.encode(commands)
        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ReolinkClientError.malformedResponse("non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ReolinkClientError.http(status: http.statusCode, body: String(data: data, encoding: .utf8))
        }
        return data
    }

    /// Reolink hubs are very easy to overload with overlapping CGI
    /// requests. Actor isolation alone does not serialize this method
    /// because `URLSession.data(for:)` suspends and the actor is
    /// re-entrant while the request is in flight. This small FIFO gate
    /// keeps one HTTP CGI request on the wire per camera session.
    private func acquireTransportSlot() async {
        if !transportBusy {
            transportBusy = true
            return
        }
        await withCheckedContinuation { continuation in
            transportWaiters.append(continuation)
        }
        transportBusy = true
    }

    private func releaseTransportSlot() {
        if transportWaiters.isEmpty {
            transportBusy = false
        } else {
            let next = transportWaiters.removeFirst()
            next.resume()
        }
    }

    private func decodeAny<T: Decodable & Sendable>(_ data: Data, as: T.Type) throws -> [CGIResponse<T>] {
        do {
            return try decoder.decode([CGIResponse<T>].self, from: data)
        } catch {
            // Some firmware return a single object instead of an array when only one command was sent.
            // safe: probe — if neither shape matches we throw the
            // original decoding error below for the precise reason.
            if let single = try? decoder.decode(CGIResponse<T>.self, from: data) {
                return [single]
            }
            throw ReolinkClientError.malformedResponse("\(error)")
        }
    }
}

extension Data {
    /// Whether this is a picture, and not an error that a camera sent in its place.
    public var isJPEG: Bool { starts(with: [0xFF, 0xD8]) }
}

public struct EmptyResult: Decodable, Sendable {
    public init() {}
    public init(from decoder: any Decoder) throws { self.init() }
}

/// Type-erased encodable wrapper used so we can mix commands of different param types in one batch.
struct AnyEncodable: Encodable, Sendable {
    let encode: @Sendable (any Encoder) throws -> Void
    let command: String

    init<P: Encodable & Sendable>(_ cmd: CGICommand<P>) {
        self.command = cmd.cmd
        // Mark the captured closure `@Sendable` explicitly — Swift 6
        // strict-concurrency rejects converting a non-sendable closure
        // value into the `@Sendable` storage type at assignment time.
        // `cmd` is `Sendable` by the generic constraint, so capturing
        // it is safe.
        self.encode = { @Sendable encoder in try cmd.encode(to: encoder) }
    }

    func encode(to encoder: any Encoder) throws {
        try encode(encoder)
    }
}

/// Trust-on-first-use TLS policy. Reolink devices ship with self-signed
/// certs by default — we record the SHA-256 of the leaf certificate on
/// the first successful HTTPS handshake and pin against it on every
/// subsequent connection. A mismatch surfaces via `onMismatch` and the
/// underlying URLSession challenge is rejected (hard block, AGENTS.md
/// §3).
public struct TLSPinningPolicy: Sendable {
    /// Base64-encoded SHA-256 of the leaf cert's DER, recorded on first
    /// successful handshake. nil = TOFU; first observation is trusted
    /// and recorded.
    public let expectedFingerprint: String?
    /// Called whenever we observe a server cert. Implementations should
    /// persist `fingerprint` to the camera entry's `tlsFingerprint`
    /// field on first observation, but the policy itself doesn't care
    /// what happens after — pinning works regardless.
    public let onObserved: @Sendable (String) -> Void
    /// Called when the observed cert fingerprint doesn't match the
    /// expected one. Implementations should surface a "trust changed"
    /// alert and offer to record the new fingerprint (the user's
    /// explicit re-trust action).
    public let onMismatch: @Sendable (_ expected: String, _ observed: String) -> Void

    /// The certificate this policy trusted first. All connections that share
    /// the policy have to show the same one. nil for `alwaysAccept`.
    private let first: First?

    private final class First: Sendable {
        let fingerprint: Mutex<String?>
        init(_ expected: String?) { fingerprint = Mutex(expected) }
    }

    /// Whether to trust the certificate. Reports it either way.
    func accepts(_ fingerprint: String) -> Bool {
        let expected = first?.fingerprint.withLock { saved -> String in
            let trusted = saved ?? fingerprint
            saved = trusted
            return trusted
        }
        if let expected, expected != fingerprint {
            onMismatch(expected, fingerprint)
            return false
        }
        if expectedFingerprint == nil { onObserved(fingerprint) }
        return true
    }

    public init(
        expectedFingerprint: String?,
        onObserved: @escaping @Sendable (String) -> Void,
        onMismatch: @escaping @Sendable (_ expected: String, _ observed: String) -> Void
    ) {
        self.expectedFingerprint = expectedFingerprint
        self.onObserved = onObserved
        self.onMismatch = onMismatch
        self.first = First(expectedFingerprint)
    }

    private init() {
        expectedFingerprint = nil
        onObserved = { _ in }
        onMismatch = { _, _ in }
        first = nil
    }

    /// Convenience policy that accepts any cert without recording or
    /// reporting — used for HTTP-only cameras and as a safe default
    /// for tests / fixtures.
    public static let alwaysAccept = TLSPinningPolicy()

    /// Compute the base64-encoded SHA-256 of a DER-encoded cert.
    public static func fingerprint(forCertificateDER der: Data) -> String {
        let digest = SHA256.hash(data: der)
        return Data(digest).base64EncodedString()
    }
}

/// URLSession delegate that enforces a `TLSPinningPolicy`. Used by
/// CGIClient. Cert mismatches reject the challenge — the URLSession
/// request fails with a transport error, which surfaces in
/// `CameraSession.connect()` as a `.error("trust changed")` status.
final class PinningTLSDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let policy: TLSPinningPolicy

    init(policy: TLSPinningPolicy) {
        self.policy = policy
    }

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
        // SecTrustGetCertificateAtIndex was deprecated in favor of
        // SecTrustCopyCertificateChain (returns CFArray). Take the
        // first (leaf) cert and hash its DER.
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let der = SecCertificateCopyData(leaf) as Data
        let fingerprint = TLSPinningPolicy.fingerprint(forCertificateDER: der)

        if policy.accepts(fingerprint) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            // Hard block. The policy's owner shows a sheet, and "Trust new
            // cert" clears the stored fingerprint for the next connect.
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
