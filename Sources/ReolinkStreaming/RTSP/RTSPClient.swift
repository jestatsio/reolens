import Foundation
import Network
import OSLog
import ReolinkAPI

private let log = Logger(subsystem: "com.reolens.streaming", category: "rtsp")

/// The description is shown to the user, so it never quotes the camera, which
/// can send its address and credentials. The live tiles offer a new password
/// for a text with "auth" or "password" in it.
public enum RTSPError: Error, CustomStringConvertible, CustomNSError {
    /// The camera never answered on this connection.
    case connectionFailed(any Error)
    /// The connection ended, or fell silent, after the camera had answered.
    case interrupted(any Error)
    case authenticationFailed
    /// The camera closed the connection when it got the login. That can be its
    /// way to refuse a password, but a full hub does it too.
    case closedAtLogin
    /// The camera fell silent when it got the login. It may have counted it.
    case unansweredLogin
    /// The camera wants a login, but offers no kind that the app can do.
    case unsupportedLogin
    case status(Int)
    case noVideoTrack
    case unsupportedCodec
    /// The stream is open, but no video arrives.
    case stalled
    /// The app closed the connection. Never shown.
    case cancelled

    public var description: String {
        switch self {
        case .connectionFailed: "The camera didn't answer. It may be off, or RTSP may be off in its port settings."
        case .interrupted: "The connection to the camera broke off."
        case .authenticationFailed: "Authentication failed"
        case .closedAtLogin: "The camera closed the connection while signing in."
        case .unansweredLogin: "The camera didn't answer while signing in."
        case .unsupportedLogin: "The camera asks for a kind of sign-in that this app doesn't support."
        case .status(404): "The camera doesn't offer this video stream."
        case .status(let code): "The camera reported a problem (error \(code))."
        case .noVideoTrack: "The camera's stream has no video in it."
        case .unsupportedCodec: "This device can't show the camera's video format."
        case .stalled: "No video is arriving from the camera."
        case .cancelled: "Cancelled"
        }
    }

    // For `ConnectErrorDetail.codes(for:)`, which log lines use.

    public static var errorDomain: String { "RTSP" }

    /// The camera's own codes start at 100.
    public var errorCode: Int {
        switch self {
        case .status(let code): code
        case .connectionFailed: 1
        case .interrupted: 2
        case .authenticationFailed: 3
        case .noVideoTrack: 4
        case .unsupportedCodec: 5
        case .stalled: 6
        case .cancelled: 7
        case .closedAtLogin: 8
        case .unsupportedLogin: 9
        case .unansweredLogin: 10
        }
    }

    public var errorUserInfo: [String: Any] {
        switch self {
        case .connectionFailed(let cause), .interrupted(let cause): [NSUnderlyingErrorKey: cause]
        default: [:]
        }
    }
}

public enum RTPChannelMessage: Sendable {
    case rtp(channel: UInt8, packet: RTPPacket)
    case rtcp(channel: UInt8, data: Data)
    case closed
}

/// An actor-isolated RTSP client over TCP with interleaved RTP/RTCP.
///
/// Lifecycle:
///   1. `connect(url:credentials:)` — opens TCP, OPTIONS, DESCRIBE, parses SDP.
///   2. `setupVideo()` — SETUP with interleaved channels 0/1.
///   3. `play()` — PLAY; returns an `AsyncStream<RTPChannelMessage>` for the caller.
///   4. `teardown()` — TEARDOWN + close the socket.
///
/// Interleaved framing per RFC 2326 §10.12:
///   `$<channel:1><length:2><RTP-or-RTCP-payload>`
public actor RTSPClient {

    public struct Configuration: Sendable {
        public let url: URL
        public let username: String
        public let password: String
        public let userAgent: String
        public let connectTimeout: TimeInterval

        public init(url: URL, username: String, password: String, userAgent: String = "Reolens/0.1", connectTimeout: TimeInterval = 5) {
            self.url = url
            self.username = username
            self.password = password
            self.userAgent = userAgent
            self.connectTimeout = connectTimeout
        }
    }

    private let config: Configuration
    private var connection: NWConnection?
    private var hasAnswered = false
    /// Why there is no connection any more.
    private var closeReason = RTSPError.cancelled
    private var cseq = 0
    private var session: String?
    private var sdp: SessionDescription?
    private var pendingResponse: CheckedContinuation<RTSPResponse, any Error>?
    private var requestBusy = false
    private var requestWaiters: [CheckedContinuation<Void, Never>] = []
    private var readBuffer = Data()
    private var dataStream: AsyncStream<RTPChannelMessage>.Continuation?
    private var receiveLoopStarted = false
    private var contentBase: String?
    /// Session timeout reported by the server in the SETUP response. Used to
    /// drive the keepalive cadence. RFC 2326 default is 60s; Reolink uses 30s.
    private(set) var sessionTimeoutSeconds: TimeInterval = 60
    private var keepaliveTask: Task<Void, Never>?

    /// Reolink and most RTSP servers expect the client to send periodic RTCP
    /// Receiver Reports. Without them the server eventually concludes the
    /// client has gone away (or its outgoing buffer fills) and stops sending
    /// RTP — which manifests as a freeze ~5–10 s into playback.
    private var rtcpInterleavedChannel: UInt8 = 1
    private var ourRtcpSSRC: UInt32 = UInt32.random(in: 1...UInt32.max)
    private var lastSenderSSRC: UInt32 = 0
    private var highestSeenSeq: UInt16 = 0
    private var rtcpTask: Task<Void, Never>?
    /// Cached challenge from the server's 401. Used to compute fresh Authorization
    /// headers per request (since HA2 = MD5(method:uri) varies).
    private var authChallenge: DigestChallenge?
    private var ncCounter: Int = 0
    private(set) var loginAccepted = false
    /// Or not answered.
    private var loginRefused = false
    /// What a keepalive can find out while the video goes on. Its error reaches
    /// nobody, so the player asks when the stream ends.
    enum Refusal {
        /// The next close or silence at a login is a refusal, too.
        case likely
        /// The camera turned down the new try as well.
        case certain
    }
    private(set) var refusal: Refusal?
    private var unansweredKeepalives = 0
    /// The camera ignored two keepalives in a row. That can be its way to refuse
    /// a password that has changed, so nothing more is sent with one.
    private var keepsLoginBack = false
    private let sessionCnonce: String = DigestAuth.makeCnonce()

    public init(configuration: Configuration) {
        self.config = configuration
    }

    /// One-shot wrapper that hides the `Sendable` weirdness of `NWConnection` callbacks.
    private final class ContinuationBox<T: Sendable>: @unchecked Sendable {
        private var continuation: CheckedContinuation<T, any Error>?
        private let lock = NSLock()

        init(_ continuation: CheckedContinuation<T, any Error>) {
            self.continuation = continuation
        }

        func resumeSuccess(_ value: T) {
            consume()?.resume(returning: value)
        }

        func resumeFailure(_ error: any Error) {
            consume()?.resume(throwing: error)
        }

        private func consume() -> CheckedContinuation<T, any Error>? {
            lock.lock()
            defer { lock.unlock() }
            let c = continuation
            continuation = nil
            return c
        }
    }

    public func connect() async throws -> SessionDescription {
        try Task.checkCancellation()
        try await openTCP()
        startReceiveLoop()

        _ = try await sendRequest(method: "OPTIONS", uri: rtspURI)
        let describeResp = try await sendRequest(
            method: "DESCRIBE",
            uri: rtspURI,
            extraHeaders: ["Accept": "application/sdp"]
        )
        guard describeResp.statusCode == 200 else {
            throw RTSPError.status(describeResp.statusCode)
        }
        // Some Reolink Home Hub channels return a Content-Base whose host is the
        // camera's INTERNAL ip (e.g. 172.16.x.x on the hub-camera link), which is
        // unreachable from the user's LAN. Only honor Content-Base if its host
        // matches the URL we used to connect — otherwise fall back to rtspURI.
        if let cbStr = describeResp.header("Content-Base") ?? describeResp.header("Content-Location"),
           let cbURL = URL(string: cbStr),
           let cbHost = cbURL.host,
           cbHost == config.url.host {
            self.contentBase = cbStr
        } else {
            self.contentBase = nil
            if describeResp.header("Content-Base") != nil {
                log.debug("Ignoring Content-Base, its host is another one")
            }
        }

        // SDP body can embed full rtsp:// URLs with credentials —
        // mark `.private` so it doesn't surface in sysdiagnose.
        if UserDefaults.standard.bool(forKey: LogRedaction.developerModeKey) {
            log.debug("DESCRIBE body (\(describeResp.body.count) bytes):\n\(describeResp.body, privacy: .private)")
        }
        let parsed = SDPParser.parse(describeResp.body)
        self.sdp = parsed
        guard parsed.firstVideoTrack != nil else { throw RTSPError.noVideoTrack }
        return parsed
    }

    public func setupVideo(interleavedChannels: (rtp: UInt8, rtcp: UInt8) = (0, 1)) async throws {
        guard let video = sdp?.firstVideoTrack else { throw RTSPError.noVideoTrack }
        self.rtcpInterleavedChannel = interleavedChannels.rtcp
        let uri = trackURI(control: video.control)
        log.debug("SETUP path=\(URL(string: uri)?.path ?? "?", privacy: .private)")
        let resp = try await sendRequest(
            method: "SETUP",
            uri: uri,
            extraHeaders: [
                "Transport": "RTP/AVP/TCP;unicast;interleaved=\(interleavedChannels.rtp)-\(interleavedChannels.rtcp)"
            ]
        )
        log.debug("SETUP response status=\(resp.statusCode) session=\(resp.header("Session") ?? "(none)", privacy: .private)")
        guard resp.statusCode == 200 else { throw RTSPError.status(resp.statusCode) }
        if let sess = resp.header("Session") {
            // `Session: 12345678;timeout=30` — parse both halves.
            let parts = sess.split(separator: ";")
            self.session = String(parts.first ?? Substring(sess))
            for part in parts.dropFirst() {
                let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if kv.count == 2, kv[0].lowercased() == "timeout", let t = TimeInterval(kv[1]), t.isFinite {
                    self.sessionTimeoutSeconds = min(max(t, 3), 3600)
                }
            }
            log.debug("Session=\(self.session ?? "?", privacy: .private) timeout=\(self.sessionTimeoutSeconds)s")
        }
    }

    public func play() async throws -> AsyncStream<RTPChannelMessage> {
        let uri = aggregateURI
        log.debug("PLAY path=\(URL(string: uri)?.path ?? "?", privacy: .private)")

        // Unbounded buffer: dropping RTP fragments under load corrupts H.265
        // FU reassembly and makes the decoder lock up. Better to grow memory
        // briefly than to lose fragments.
        let (stream, continuation) = AsyncStream<RTPChannelMessage>.makeStream(bufferingPolicy: .unbounded)
        // Before PLAY, because the first picture can arrive along with the
        // answer, and the next one takes seconds.
        self.dataStream = continuation
        let resp = try await sendRequest(
            method: "PLAY",
            uri: uri,
            extraHeaders: ["Range": "npt=0.000-"]
        )
        log.debug("PLAY response status=\(resp.statusCode)")
        guard resp.statusCode == 200 else { throw RTSPError.status(resp.statusCode) }
        // The camera can close along with its answer.
        guard connection != nil else { throw closeReason }

        // Fire an immediate keepalive so the server sees activity right away,
        // then begin the periodic schedule.
        Task { [weak self] in await self?.sendKeepalive() }
        startKeepalive()
        startRTCPReports()
        return stream
    }

    /// Periodically transmit an RTCP Receiver Report. Servers use this as a
    /// signal that the receiver is alive and able to consume more RTP. Without
    /// it, Reolink (and many other RTSP servers) stop sending RTP after the
    /// outgoing buffer fills — typically a 5–10s window.
    private func startRTCPReports() {
        rtcpTask?.cancel()
        rtcpTask = Task { [weak self] in
            while !Task.isCancelled {
                // safe: Task.sleep(_:) only throws on cancellation, and the
                // surrounding loop guards on Task.isCancelled — swallowing
                // the throw is intentional.
                try? await Task.sleep(for: .seconds(2))
                guard let self else { return }
                await self.sendRTCPReceiverReport()
            }
        }
    }

    private func sendRTCPReceiverReport() async {
        // Build an RTCP Receiver Report with one report block. 32 bytes total.
        // Header (4): V=2, P=0, RC=1 = 0x81; PT=201 = 0xC9; Length = 7 (in 32-bit words, minus 1).
        // Sender SSRC (4): our SSRC.
        // Report Block (24): SSRC of source, fraction lost, cumulative lost,
        //   extended highest sequence number, jitter, LSR, DLSR.
        let senderSSRC = lastSenderSSRC
        guard senderSSRC != 0 else { return }

        var rr = Data(count: 32)
        rr[0] = 0x81                                 // V=2, P=0, RC=1
        rr[1] = 0xC9                                 // PT=201 (RR)
        rr[2] = 0x00
        rr[3] = 0x07                                 // length=7 → 32 bytes
        writeUInt32(ourRtcpSSRC, to: &rr, offset: 4)
        writeUInt32(senderSSRC, to: &rr, offset: 8)
        // fraction lost (1) + cumulative lost (3) = 4 bytes of zeros (no losses reported)
        rr[12] = 0; rr[13] = 0; rr[14] = 0; rr[15] = 0
        writeUInt32(UInt32(highestSeenSeq), to: &rr, offset: 16) // extended highest seq
        writeUInt32(0, to: &rr, offset: 20)          // jitter = 0
        writeUInt32(0, to: &rr, offset: 24)          // LSR = 0 (no SR yet seen)
        writeUInt32(0, to: &rr, offset: 28)          // DLSR = 0

        // Wrap in TCP-interleaved frame: '$' channel length payload.
        var frame = Data(capacity: 4 + rr.count)
        frame.append(0x24)
        frame.append(rtcpInterleavedChannel)
        frame.append(UInt8((rr.count >> 8) & 0xFF))
        frame.append(UInt8(rr.count & 0xFF))
        frame.append(rr)

        guard connection != nil, rtcpTask?.isCancelled == false else { return }
        do {
            try await sendData(frame)
        } catch RTSPError.cancelled {
            // Expected during teardown.
        } catch {
            log.debug("RTCP RR send failed: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
        }
    }

    private func writeUInt32(_ value: UInt32, to data: inout Data, offset: Int) {
        data[offset]     = UInt8((value >> 24) & 0xFF)
        data[offset + 1] = UInt8((value >> 16) & 0xFF)
        data[offset + 2] = UInt8((value >> 8) & 0xFF)
        data[offset + 3] = UInt8(value & 0xFF)
    }

    /// Sends an RTSP OPTIONS with the active Session header every half-timeout
    /// to prevent the server from tearing the stream down.
    private func startKeepalive() {
        keepaliveTask?.cancel()
        // Use 1/3 of the session timeout so we always have at least 2 successful
        // round-trips before the server would consider the session stale.
        let interval = max(3, sessionTimeoutSeconds / 3)
        log.debug("Starting RTSP keepalive every \(interval, format: .fixed(precision: 1))s")
        keepaliveTask = Task { [weak self] in
            while !Task.isCancelled {
                // safe: Task.sleep cancellation throw is intentional.
                try? await Task.sleep(for: .seconds(interval))
                guard let self else { return }
                await self.sendKeepalive()
            }
        }
    }

    private func sendKeepalive() async {
        // Skip if the connection is already torn down — keepalive losing the
        // race against close() is expected, not an error worth logging at
        // .error level.
        guard connection != nil, keepaliveTask?.isCancelled == false else { return }
        do {
            _ = try await sendRequest(method: "OPTIONS", uri: aggregateURI)
            unansweredKeepalives = 0
        } catch RTSPError.cancelled {
            // Connection closed mid-request — silent.
        } catch RTSPError.interrupted(POSIXError.ETIMEDOUT) {
            unansweredKeepalives += 1
            log.debug("Keepalive without an answer")
            if unansweredKeepalives == 2, authChallenge != nil {
                keepsLoginBack = true
                refusal = refusal ?? .likely
            }
        } catch {
            log.debug("Keepalive failed: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
        }
    }

    public func teardown() async {
        if connection != nil {
            // Best-effort: a failed TEARDOWN doesn't block client-side
            // cleanup (close() always runs), but log so a regression
            // that breaks shutdown for every session doesn't disappear
            // silently. The connection-cancelled case is expected when
            // a stream tears down due to a network drop. (0.5.0 hardening
            // pass: replace try? swallows with logged catches.)
            do {
                _ = try await sendRequest(method: "TEARDOWN", uri: aggregateURI)
            } catch RTSPError.cancelled {
                // expected on ungraceful close — silent.
            } catch {
                log.debug("TEARDOWN failed: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            }
        }
        close()
    }

    public func close() { close(because: .cancelled) }

    private func close(because reason: RTSPError) {
        closeReason = reason
        keepaliveTask?.cancel()
        keepaliveTask = nil
        rtcpTask?.cancel()
        rtcpTask = nil
        dataStream?.yield(.closed)
        dataStream?.finish()
        dataStream = nil
        connection?.cancel()
        connection = nil
        if let pending = pendingResponse {
            pending.resume(throwing: reason)
            pendingResponse = nil
        }
    }

    // MARK: - private

    private func lost(_ cause: any Error) -> RTSPError {
        hasAnswered ? .interrupted(cause) : .connectionFailed(cause)
    }

    /// The URI we put in the RTSP request line. Reolink (and most RTSP servers)
    /// reject URIs that embed `user:pass@` — credentials must go through the
    /// `Authorization: Digest` header instead. Build a clean version once.
    private var rtspURI: String { Self.makeCleanURI(config.url) }

    static func makeCleanURI(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false) ?? URLComponents()
        components.user = nil
        components.password = nil
        return components.url?.absoluteString ?? url.absoluteString
    }

    /// The URI used for aggregate-level requests (PLAY, PAUSE, TEARDOWN) and as
    /// the base for track-level URIs (SETUP). Uses `Content-Base` from the
    /// DESCRIBE response if it matches the connected host; otherwise falls back
    /// to the original RTSP URL. Reolink's hub returns a canonicalized
    /// `Content-Base` and won't start streaming if PLAY uses a different URI
    /// than SETUP — so unify all requests on this value.
    private var aggregateURI: String { contentBase ?? rtspURI }

    private func trackURI(control: String?) -> String {
        let base = aggregateURI
        guard let control, !control.isEmpty else { return base }
        if control == "*" { return base }
        if control.hasPrefix("rtsp://") { return control }
        if base.hasSuffix("/") { return base + control }
        return base + "/" + control
    }

    private func openTCP() async throws {
        let host = NWEndpoint.Host(config.url.host ?? "")
        let port = NWEndpoint.Port(rawValue: UInt16(config.url.port ?? 554)) ?? 554
        let conn = NWConnection(host: host, port: port, using: .tcp)
        self.connection = conn

        // Use an isolated continuation to avoid Sendable closure capture issues.
        let connectionRef = conn
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
            // Box the continuation so the @Sendable handler only sees a class reference.
            let box = ContinuationBox(cont)
            let timeoutTask = Task {
                do {
                    try await Task.sleep(for: .seconds(self.config.connectTimeout))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                box.resumeFailure(RTSPError.connectionFailed(POSIXError(.ETIMEDOUT)))
                connectionRef.cancel()
            }
            connectionRef.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    timeoutTask.cancel()
                    box.resumeSuccess(())
                case .failed(let err):
                    timeoutTask.cancel()
                    box.resumeFailure(RTSPError.connectionFailed(err))
                // Nothing listens on the port, so there is nothing to wait for.
                case .waiting(.posix(.ECONNREFUSED)):
                    timeoutTask.cancel()
                    box.resumeFailure(RTSPError.connectionFailed(NWError.posix(.ECONNREFUSED)))
                    connectionRef.cancel()
                case .cancelled:
                    timeoutTask.cancel()
                    box.resumeFailure(RTSPError.cancelled)
                default:
                    break
                }
            }
            connectionRef.start(queue: .global(qos: .userInitiated))
        }
        // Replace the handler with a no-op after we're ready, so subsequent state changes
        // don't try to resume an already-consumed continuation.
        conn.stateUpdateHandler = { _ in }
    }

    private func sendRequest(
        method: String,
        uri: String,
        extraHeaders: [String: String] = [:]
    ) async throws -> RTSPResponse {
        await enterRequest()
        defer { leaveRequest() }
        // Cameras lock an account after a few wrong logins, so a refused one
        // isn't sent again, not even with a keepalive or TEARDOWN.
        guard !loginRefused else { throw RTSPError.authenticationFailed }

        // If we already have a challenge, attach a fresh Authorization computed from
        // it for THIS request's method+uri+nc. Otherwise send unauthenticated; the
        // server will challenge us with 401.
        var login = currentAuthorization(for: method, uri: uri)
        var hasNewTry = true
        while true {
            cseq += 1
            let response: RTSPResponse
            do {
                response = try await rawSend(method: method, uri: uri, cseq: cseq, authorization: login, extraHeaders: extraHeaders)
            } catch RTSPError.interrupted(let cause) where !hasNewTry {
                // The camera has just turned down a login.
                if !loginAccepted { throw RTSPError.closedAtLogin }
                // At SETUP or PLAY, a full hub can do this.
                guard method == "OPTIONS", Self.canBeRefusal(cause) else { throw RTSPError.interrupted(cause) }
                loginRefused = true
                refusal = .certain
                throw RTSPError.authenticationFailed
            }
            // The camera wants a login for this one, and doesn't get it.
            if keepsLoginBack { return response }
            // Once the camera has accepted the login, a 403 is about this
            // stream. Not one to OPTIONS, the keepalive: that has no stream.
            guard response.statusCode == 401
                || (response.statusCode == 403 && login != nil && (!loginAccepted || method == "OPTIONS")) else {
                if login != nil { loginAccepted = true }
                return response
            }
            let challenge = response.statusCode == 401
                ? response.header("WWW-Authenticate").flatMap(DigestChallenge.init(headerValue:)) : nil
            guard let challenge, login == nil || (hasNewTry && deservesNewTry(challenge)) else {
                log.warning("RTSP \(method, privacy: .public) login refused status=\(response.statusCode)")
                loginRefused = true
                // Only a keepalive gets a 403 here once a login was accepted. Some
                // cameras may refuse just that, so the next address gets one login.
                if login != nil { refusal = response.statusCode == 403 && loginAccepted ? .likely : .certain }
                throw login == nil ? RTSPError.unsupportedLogin : .authenticationFailed
            }
            log.info("RTSP \(method, privacy: .public) received Digest challenge realm=\(challenge.realm, privacy: .private) qop=\(challenge.qop ?? "<none>", privacy: .private); retrying")
            if login != nil { hasNewTry = false }
            authChallenge = challenge
            ncCounter = 0
            login = currentAuthorization(for: method, uri: uri)
        }
    }

    /// The camera closed the connection or fell silent. Any other cause is the
    /// network's.
    private static func canBeRefusal(_ cause: any Error) -> Bool {
        switch cause {
        case NWError.posix(.ECONNRESET), POSIXError.ETIMEDOUT: true
        default: false
        }
    }

    /// Whether the camera turned down an old challenge, not the password. It
    /// sends a new nonce with every refusal, so that alone says something only
    /// after it has accepted the password.
    private func deservesNewTry(_ challenge: DigestChallenge) -> Bool {
        guard let old = authChallenge else { return false }
        return challenge.isStale || challenge.realm != old.realm || (loginAccepted && challenge.nonce != old.nonce)
    }

    private func enterRequest() async {
        if !requestBusy {
            requestBusy = true
            return
        }
        await withCheckedContinuation { continuation in
            requestWaiters.append(continuation)
        }
    }

    private func leaveRequest() {
        if requestWaiters.isEmpty {
            requestBusy = false
        } else {
            let next = requestWaiters.removeFirst()
            next.resume()
        }
    }

    /// Compute a fresh `Authorization: Digest …` value for this request, if we
    /// have a cached challenge. Returns nil before the first 401.
    private func currentAuthorization(for method: String, uri: String) -> String? {
        guard let challenge = authChallenge, !keepsLoginBack else { return nil }
        ncCounter += 1
        let nc = String(format: "%08x", ncCounter)
        return DigestAuth.response(
            username: config.username,
            password: config.password,
            method: method,
            uri: uri,
            challenge: challenge,
            cnonce: sessionCnonce,
            nc: nc
        )
    }

    private func rawSend(
        method: String,
        uri: String,
        cseq: Int,
        authorization: String?,
        extraHeaders: [String: String]
    ) async throws -> RTSPResponse {
        var lines: [String] = [
            "\(method) \(uri) RTSP/1.0",
            "CSeq: \(cseq)",
            "User-Agent: \(config.userAgent)"
        ]
        if let session { lines.append("Session: \(session)") }
        if let authorization { lines.append("Authorization: \(authorization)") }
        for (k, v) in extraHeaders { lines.append("\(k): \(v)") }
        lines.append("\r\n")

        let request = lines.joined(separator: "\r\n")
        try await sendData(Data(request.utf8))
        do {
            return try await awaitResponse()
        } catch RTSPError.interrupted(let cause) where authorization != nil && !loginAccepted {
            switch cause {
            case NWError.posix(.ECONNRESET):
                throw RTSPError.closedAtLogin
            case POSIXError.ETIMEDOUT:
                loginRefused = true
                throw RTSPError.unansweredLogin
            default:
                throw RTSPError.interrupted(cause)
            }
        }
    }

    private func sendData(_ data: Data) async throws {
        guard let connection else { throw closeReason }
        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
                let box = ContinuationBox(cont)
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error { box.resumeFailure(error) }
                    else { box.resumeSuccess(()) }
                })
            }
        } catch {
            throw lost(error)
        }
    }

    func awaitResponse(timeout: TimeInterval = 8) async throws -> RTSPResponse {
        // Schedule a timeout that resumes the continuation with an error if the
        // server is unresponsive. The actor serializes resume/clear so we won't
        // double-resume.
        let timeoutTask = Task<Void, Never> { [weak self] in
            // safe: Task.sleep cancellation throw is intentional —
            // when the awaited response arrives the timeout task is
            // cancelled and the throw short-circuits this block.
            try? await Task.sleep(for: .seconds(timeout))
            if Task.isCancelled { return }
            await self?.failPendingResponse(with: POSIXError(.ETIMEDOUT))
        }
        defer { timeoutTask.cancel() }

        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<RTSPResponse, any Error>) in
            self.pendingResponse = cont
            tryDeliverPendingResponse()
            // Nothing else ends the wait if the connection closed before it.
            if connection == nil { close(because: closeReason) }
        }
    }

    private func failPendingResponse(with error: any Error) {
        guard let cont = pendingResponse else { return }
        pendingResponse = nil
        cont.resume(throwing: lost(error))
    }

    private func tryDeliverPendingResponse() {
        guard let cont = pendingResponse else { return }
        // Consume any pending data first.
        consumeBuffer()
        // After consuming, see if we can parse a response.
        if let (resp, consumed) = RTSPMessageParser.parse(readBuffer), consumed <= readBuffer.count {
            readBuffer.removeFirst(consumed)
            hasAnswered = true
            pendingResponse = nil
            cont.resume(returning: resp)
            // Video can follow in the same read.
            consumeBuffer()
        }
    }

    private func startReceiveLoop() {
        guard !receiveLoopStarted, let connection else { return }
        receiveLoopStarted = true
        scheduleReceive(connection: connection)
    }

    private func scheduleReceive(connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            Task { await self.handleReceived(data: data, isComplete: isComplete, error: error) }
        }
    }

    func handleReceived(data: Data?, isComplete: Bool, error: NWError?) {
        if let data, !data.isEmpty {
            readBuffer.append(data)
            // The longest answer and the longest packet together are shorter.
            guard readBuffer.count <= 2 * RTSPMessageParser.maxBody else {
                readBuffer = Data()
                close(because: lost(NWError.posix(.EMSGSIZE)))
                return
            }
            // Drain the buffer until no further progress can be made. A TCP
            // chunk may contain a text response followed by interleaved RTP, or
            // interleaved RTP followed by more text — keep alternating until
            // both `consumeBuffer` and `tryDeliverPendingResponse` are idle.
            var lastSize = -1
            while readBuffer.count != lastSize {
                lastSize = readBuffer.count
                consumeBuffer()
                tryDeliverPendingResponse()
            }
        }
        if isComplete || error != nil {
            // Without an error, the camera closed the connection in good order.
            close(because: lost(error ?? .posix(.ECONNRESET)))
            return
        }
        if let connection { scheduleReceive(connection: connection) }
    }

    /// Drain interleaved RTP/RTCP packets from the buffer until we hit either
    /// the end of the buffer or text data (an RTSP response).
    private func consumeBuffer() {
        while !readBuffer.isEmpty {
            if readBuffer[readBuffer.startIndex] != 0x24 { // '$'
                // RTSP text response — leave it for the message parser.
                return
            }
            guard readBuffer.count >= 4 else { return }
            let channel = readBuffer[readBuffer.startIndex + 1]
            let length = Int(UInt16(readBuffer[readBuffer.startIndex + 2]) << 8
                | UInt16(readBuffer[readBuffer.startIndex + 3]))
            guard readBuffer.count >= 4 + length else { return }
            let payload = readBuffer.subdata(in: (readBuffer.startIndex + 4)..<(readBuffer.startIndex + 4 + length))
            readBuffer.removeFirst(4 + length)

            if channel % 2 == 0 {
                if let pkt = RTPPacket(raw: payload) {
                    rtpPacketCount += 1
                    lastSenderSSRC = pkt.ssrc
                    highestSeenSeq = pkt.sequenceNumber
                    if rtpPacketCount == 1 {
                        log.debug("First RTP packet: channel=\(channel) seq=\(pkt.sequenceNumber) ts=\(pkt.timestamp) ssrc=\(pkt.ssrc) payloadBytes=\(pkt.payload.count)")
                    }
                    dataStream?.yield(.rtp(channel: channel, packet: pkt))
                }
            } else {
                dataStream?.yield(.rtcp(channel: channel, data: payload))
            }
        }
    }

    private var rtpPacketCount: Int = 0
}
