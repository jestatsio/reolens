import Foundation
import Observation
import ReolinkAPI
import ReolinkBaichuan
import OSLog

private let log = Logger(subsystem: "com.reolens.app", category: "session")

public enum ConnectionStatus: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case error(String)
}

/// AI/motion event received from the Baichuan push stream. Used to retro-tag
/// recordings whose time range overlaps the event time.
public struct TimestampedAIEvent: Sendable, Hashable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let channelID: Int
    public let kind: BaichuanEvent.Kind
    /// e.g. "people", "vehicle", "dog_cat" if `kind == .ai(...)`, else nil.
    public let aiTag: String?

    public init(id: UUID = UUID(), timestamp: Date, channelID: Int, kind: BaichuanEvent.Kind, aiTag: String?) {
        self.id = id
        self.timestamp = timestamp
        self.channelID = channelID
        self.kind = kind
        self.aiTag = aiTag
    }

    public var detectionType: DetectionType? {
        if let aiTag { return DetectionType.fromReolinkString(aiTag) }
        if case .motionStart = kind { return .motion }
        return nil
    }
}

@MainActor
@Observable
public final class CameraSession {
    /// Writable so a rename reaches open screens.
    public internal(set) var entry: CameraEntry
    /// LAN credentials supplied at init time.
    public let credentials: CameraCredentials
    /// CGI client bound to `credentials`. External callers access
    /// fresh state each read.
    public private(set) var client: CGIClient
    /// RTSP/HTTP URL builder bound to `credentials`.
    public private(set) var streamURLs: StreamURLs
    /// TLS pinning policy passed at init. Held so transport
    /// reconfigurations rebuild a `CGIClient` with the same setting.
    private let tlsPolicy: TLSPinningPolicy
    /// nil outside tests: the CGI client makes its own.
    private let urlSession: URLSession?
    private let now: @Sendable () -> ContinuousClock.Instant
    /// Set for a camera of the demo. It never connects to anything.
    let sample: SampleCamera?
    /// Tests replace these three.
    @ObservationIgnored
    var recordError: (AppError) -> Void = { AppErrorRecorder.recordAsync($0, context: "camera.connect") }
    @ObservationIgnored
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    @ObservationIgnored
    var makeBaichuanClient: (BaichuanCredentials) -> BaichuanClient = { BaichuanClient(credentials: $0) }
    /// For a session that only finds out whether a login works, before the camera is
    /// saved: no polling, no events, and no coming back after a refused password.
    @ObservationIgnored
    var onlyChecksLogin = false
    /// Port 9000 answered this connect, but neither yes nor no to the login.
    @ObservationIgnored
    private var baichuanAnswered = false
    @ObservationIgnored
    private var missedEvents = MissedEvents()

    public var status: ConnectionStatus = .disconnected
    /// Why the last connect failed.
    @ObservationIgnored
    private(set) var failure: ConnectFailureMessage.Reason?
    /// 0.5.0 Theme E — richer step-by-step progress signal for the UI.
    /// Kept alongside `status` (which older view code reads) so the
    /// migration is incremental.
    public var connectionStage: ConnectionStage = .idle
    /// Retry attempt counter exposed for UIs that want to show
    /// "(retry 2)" badges on a long connect.
    public var connectionAttempt: Int = 0
    public var deviceInfo: DeviceInfo?
    public var channels: [ChannelStatus] = [] {
        didSet {
            for channel in channels {
                guard let name = channel.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { continue }
                knownNames[channel.channel] = name
            }
        }
    }
    /// `channels` filtered to drop the empty paired-camera slots that
    /// Reolink Home Hub reports for unused channels (no name AND no
    /// typeInfo). Use this anywhere the UI shows real cameras to the
    /// user — sidebars, grid layouts, primary pickers — so we don't
    /// have to duplicate the filter at every call site.
    public var liveChannels: [ChannelStatus] {
        channels.filter { ch in
            (ch.name?.isEmpty == false) || (ch.typeInfo?.isEmpty == false)
        }
    }
    /// What widgets call a camera: its own name, or its hub's when it has none.
    func name(of channel: ChannelStatus) -> String { Self.name(of: channel, on: entry) }

    static func name(of channel: ChannelStatus, on entry: CameraEntry) -> String {
        let name = channel.name?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? entry.displayName : name
    }

    /// What alerts call a camera. Never empty. A hub can leave a name out, for example
    /// while the camera is out of reach, so the last one it gave counts, too.
    func alertName(channel id: Int) -> String {
        let name = channels.first { $0.channel == id }?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !name.isEmpty { return name }
        if let known = knownNames[id] { return known }
        let device = entry.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = "Camera \(id + 1)"
        if device.isEmpty { return number }
        return deviceInfo?.isNVR == true || id > 0 || channels.count > 1 ? "\(device), \(number)" : device
    }
    /// The last name of each channel, by channel number.
    @ObservationIgnored private var knownNames: [Int: String] = [:]
    public var motionState: [Int: Bool] = [:]
    public var aiTriggered: [Int: Bool] = [:]

    /// Rolling log of Baichuan-delivered AI events, newest first. Capped at
    /// `eventLogCapacity` entries per channel.
    public var aiEventLog: [TimestampedAIEvent] = []
    public static let eventLogCapacity = 500
    private static let initialMotionPollDelaySeconds: TimeInterval = 3
    private static let motionPollIntervalSeconds: TimeInterval = 10

    /// Battery info per channel (only present for battery-powered cameras).
    /// Updated from Baichuan msg 252 (`batteryInfoList`) pushes, which the
    /// hub emits every few seconds for each paired battery cam.
    public var batteryByChannel: [Int: BaichuanBatteryInfo] = [:]

    private(set) var baichuanTask: Task<Void, Never>?
    private(set) var comeBackTask: Task<Void, Never>?
    private var batteryTask: Task<Void, Never>?
    private var connectTask: Task<Void, Never>?
    /// 0.7.0 Phase 4b — set after the first successful UID
    /// fetch within this session's lifetime, so the per-
    /// reconnect Baichuan loop doesn't re-issue `msg_id=114`
    /// every time the TCP connection blips. The persisted UID
    /// on `CameraEntry` is the cross-session source of truth;
    /// this flag just avoids redundant fetches inside a single
    /// app run.
    private var uidCapturedThisSession: Bool = false
    private var connectGeneration: Int = 0
    /// One-shot guard so a single `connect()` only ever tries the
    /// HTTP→HTTPS transport upgrade once. Newer Reolink firmware (3.1.0.x)
    /// disables plain HTTP and leaves only HTTPS reachable; when an HTTP
    /// attempt is refused at the port we rebuild the client over HTTPS:443
    /// and retry. Reset at the start of every fresh connect. GitHub #76.
    private var usingHTTPSFallback = false
    /// Set when the session connected over the **Baichuan** control plane
    /// (port 9000) because the camera's HTTP/HTTPS CGI API is off entirely
    /// (newer firmware, e.g. CX410). Live video still rides RTSP and events
    /// ride Baichuan; PTZ routes through Baichuan; CGI-only features (recording
    /// search, snapshots) degrade gracefully. Reset on every fresh connect.
    /// GitHub #76.
    public private(set) var usingBaichuanControl = false
    /// Whether the device's recordings can't be looked up, because that needs its web API.
    /// Until it has connected, what was so the last time counts.
    var hasNoWebAPI: Bool { status == .connected ? usingBaichuanControl : entry.controlTransport == .baichuan }
    /// Stays true. After `disconnect()`, `status` and `connectionStage` are as at the start.
    private(set) var hasTriedToConnect = false
    /// `status`, but a device that is still waiting for its first try counts as connecting.
    var expectedStatus: ConnectionStatus { status == .disconnected && !hasTriedToConnect ? .connecting : status }
    /// 0.6.0 Slice 14 — polling lifecycle extracted to `PollManager`.
    /// Replaces the prior `pollTask` + `foregroundCGIOperationDepth +
    /// shouldResumePollingAfterForegroundCGI` triad. `@Observation
    /// Ignored` keeps the property out of the SwiftUI observation
    /// graph (the manager exposes its own observable state if a UI
    /// later needs to surface paused / running). Implicitly-unwrapped
    /// because `@Observable` is incompatible with `lazy`, so we set
    /// this in `init` after the other stored properties.
    @ObservationIgnored
    private(set) var pollManager: PollManager!
    public private(set) var baichuanClient: BaichuanClient?
    /// What the camera or hub says it can do, once a camera screen has asked.
    private var ability: Ability?
    private let ptzSender = PTZSender()
    /// Every search for recordings goes through it.
    let searchLine = SearchLine()

    public init(
        entry: CameraEntry,
        credentials: CameraCredentials,
        tlsPolicy: TLSPinningPolicy = .alwaysAccept,
        urlSession: URLSession? = nil,
        sample: SampleCamera? = nil,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.entry = entry
        self.credentials = credentials
        self.tlsPolicy = tlsPolicy
        self.urlSession = urlSession
        self.sample = sample
        self.now = now
        self.client = CGIClient(credentials: credentials, urlSession: urlSession, tlsPolicy: tlsPolicy, now: now)
        self.streamURLs = StreamURLs(credentials: credentials)
        // PollManager captures `self` weakly so the session can vend
        // it via `init` without the cycle SwiftUI normally flags.
        self.pollManager = PollManager(
            initialDelay: Self.initialMotionPollDelaySeconds,
            intervalProvider: { @MainActor in
                AdaptivePollSchedule.shared.currentIntervalSeconds
            },
            shouldContinue: { @MainActor [weak self] in
                self?.status == .connected
            },
            work: { @MainActor [weak self] in
                await self?.pollOnce()
            }
        )
    }

    /// Re-attempt a hung or failed connection. Tears down any half-open
    /// CGI state, then runs `connect()` again. Used by the "Try Again"
    /// button the UI shows after the connection has been stuck in
    /// `.connecting` for ~12 seconds. URLSession requests in flight
    /// don't observe Task cancellation, so a previously-hung `connect`
    /// may still resolve in the background after this — `status` will
    /// reflect the most recent attempt to finish either way.
    public func reconnect() async {
        connectTask?.cancel()
        connectTask = nil
        connectGeneration += 1
        await client.logout()
        await client.forgetLoginRefusal()
        await connect()
    }

    public func connect(policy: ConnectRetryPolicy = .default) async {
        if status == .connected { return }
        if let sample {
            deviceInfo = DeviceInfo(name: entry.displayName, channelNum: sample.channelStatuses.count, type: "Hub")
            channels = sample.channelStatuses
            status = .connected
            connectionStage = .connected
            return
        }
        if let connectTask {
            await connectTask.value
            return
        }

        connectGeneration += 1
        let generation = connectGeneration
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runConnect(policy: policy)
            // Not after `task.value`: a retry that this try has started would
            // join it instead of asking the camera.
            if self.connectGeneration == generation { self.connectTask = nil }
        }
        connectTask = task
        await task.value
    }

    /// Result of the attempt loop, turned into a connection
    /// state by `runConnect`.
    private enum HostAttemptOutcome {
        /// Connect succeeded — the session is now `.connected`.
        case succeeded
        /// Credentials were rejected, so retrying won't help.
        case authFailure(ConnectFailureMessage.Reason)
        /// Couldn't reach the host (timeout / network error
        /// / non-auth error).
        case unreachable(any Error)
        /// Overall deadline elapsed while retries were in
        /// flight.
        case deadlineExceeded(lastError: (any Error)?)
    }

    private func runConnect(policy: ConnectRetryPolicy) async {
        hasTriedToConnect = true
        // The hub, the Local API, and every screen that opens connect by
        // themselves. None of them may try a refused password while it rests.
        if let refusal = await client.loginRefusal {
            failRefused(ConnectFailureMessage.classify(refusal))
            return
        }
        status = .connecting
        failure = nil
        connectionAttempt = 0
        usingHTTPSFallback = false
        usingBaichuanControl = false
        // A hub can have another camera on a channel by now.
        ability = nil
        baichuanAnswered = false
        let deadline = Date().addingTimeInterval(policy.overallDeadlineSeconds)

        // iOS only: a missing Local Network permission silently
        // strands every camera request for ~30 s before the
        // URLSession deadline trips. Probe up front so the UI can
        // surface "Allow Local Network" instead of an unexplained
        // spinner. macOS short-circuits to .granted.
        connectionStage = .awaitingLocalNetworkPermission
        let permission = await LocalNetworkPermission.check(timeoutSeconds: 0.4)
        switch permission {
        case .denied:
            failure = .localNetworkDenied
            status = .error("Local Network permission denied")
            connectionStage = .failed(reason: "Allow Local Network in Settings → Privacy → Local Network")
            return
        case .pending:
            // Permission prompt is showing; the user will tap shortly.
            // Don't fail — proceed and let the first request show the
            // prompt. The progress label tells them what we're waiting on.
            log.info("Local Network permission pending; proceeding optimistically")
        case .granted, .unknown:
            break
        }

        // 0.9.0 A4 — a camera we previously reached only over Baichuan (its
        // HTTP/HTTPS CGI API is off) will just refuse 80/443 again, so skip
        // straight to the Baichuan control plane. Additive: nil / .http /
        // .https entries fall through to the normal CGI-first loop below, so
        // normal cameras are unaffected. On failure (the camera re-enabled its
        // web API, or a transient blip) fall through to the full probe so a
        // stale persisted value can't strand the camera. GitHub #76.
        var maySignInOverBaichuan = true
        if entry.controlTransport == .baichuan, !Task.isCancelled, Date() < deadline {
            if await tryBaichuanControlFallback() { return }
            // A check signs in once. The camera may count this one.
            if onlyChecksLogin { maySignInOverBaichuan = false }
            log.notice("persisted Baichuan transport failed; falling back to full CGI probe")
        }

        // Reolens is LAN-only: it reaches the camera on the user's home
        // network (or via an overlay like Tailscale that exposes the LAN
        // from anywhere). There's no public-internet fallback path.
        let outcome = await attemptHostUntilDeadline(
            deadline: deadline,
            policy: policy
        )
        switch outcome {
        case .succeeded:
            return
        case .authFailure(let reason):
            failRefused(reason)
        case .unreachable(let err):
            if maySignInOverBaichuan, Self.suggestsClosedAPIPort(err), await tryBaichuanControlFallback() { return }
            // Closed web ports aren't the reason if something answered on port 9000.
            failure = baichuanAnswered && Self.suggestsClosedAPIPort(err) ? .unreadable : ConnectFailureMessage.classify(err)
            let reason = Self.connectionFailureMessage(for: err, bothWebPortsRefused: Self.suggestsClosedAPIPort(err) && usingHTTPSFallback)
            status = .error(reason)
            connectionStage = .failed(reason: reason)
        case .deadlineExceeded(let err?):
            if maySignInOverBaichuan, Self.suggestsClosedAPIPort(err), await tryBaichuanControlFallback() { return }
            // Closed web ports aren't the reason if something answered on port 9000.
            failure = baichuanAnswered && Self.suggestsClosedAPIPort(err) ? .unreadable : ConnectFailureMessage.classify(err)
            let reason = Self.connectionFailureMessage(for: err, bothWebPortsRefused: Self.suggestsClosedAPIPort(err) && usingHTTPSFallback)
            status = .error(reason)
            connectionStage = .failed(reason: reason)
        case .deadlineExceeded(nil):
            failure = .timedOut
            status = .error("Couldn't reach the camera")
            connectionStage = .failed(reason: "Couldn't reach the camera. Try again.")
        }
    }

    private func fail(_ reason: String) {
        status = .error(reason)
        connectionStage = .failed(reason: reason)
    }

    /// The camera refuses the password. Polling ends with the session, and only the
    /// Mac hub connects sessions again, so the session also does it itself.
    private func failRefused(_ reason: ConnectFailureMessage.Reason) {
        // The camera was removed, or a newer try is running.
        guard !Task.isCancelled else { return }
        failure = reason
        fail(ConnectFailureMessage.text(for: reason))
        if onlyChecksLogin { return }
        pollManager.stop()
        comeBackTask?.cancel()
        comeBackTask = Task { [weak self, sleep] in
            while self?.status != .connected,
                  let delay = await self?.client.reconnectDelay,
                  (try? await sleep(delay)) != nil, !Task.isCancelled {
                await self?.connect()
            }
        }
    }

    /// Run the per-attempt retry loop against the camera's LAN host
    /// (`credentials.host`). Returns when the connect succeeds
    /// (terminal), credentials are rejected (terminal), every attempt
    /// has failed with non-auth errors, or the wall-clock deadline
    /// elapses.
    private func attemptHostUntilDeadline(
        deadline: Date,
        policy: ConnectRetryPolicy
    ) async -> HostAttemptOutcome {
        var lastError: (any Error)?
        var lastDetail: String?
        var attempt = 0
        var maxAttempts = policy.maxAttempts
        while attempt < maxAttempts, !Task.isCancelled, Date() < deadline {
            attempt += 1
            connectionAttempt = attempt
            connectionStage = .loggingIn(attempt: attempt)
            let started = ContinuousClock.now
            var request = "Login"
            do {
                _ = try await client.login()

                // Keep the first metadata pass serialized. Reolink hubs
                // are sensitive to overlapping CGI requests during the
                // first login window; shaving a few hundred milliseconds
                // here is not worth turning startup into a coin toss.
                connectionStage = .fetchingDeviceMetadata
                request = "GetDevInfo"
                let info = try await client.send(Commands.getDevInfo(), as: DeviceInfoEnvelope.self)
                deviceInfo = info.DevInfo

                if info.DevInfo.isNVR {
                    request = "GetChannelstatus"
                    let raw = try await client.sendCapturingRaw(Commands.getChannelStatus())
                    // Raw GetChannelstatus payloads carry per-channel
                    // UIDs and hardware-fingerprinting fields. Gate
                    // behind developer mode AND emit at .debug so the
                    // dump doesn't surface in sysdiagnose exports for
                    // ordinary users. AGENTS.md §11.
                    if CameraStore.developerModeIsOn, let pretty = String(data: raw, encoding: .utf8) {
                        log.debug("GetChannelstatus raw payload (first 4 KB):\n\(pretty.prefix(4096), privacy: .private)")
                    }
                    let env = try JSONDecoder().decode([CGIResponse<ChannelStatusEnvelope>].self, from: raw)
                    // The camera's other protocol has one byte for the channel.
                    channels = (env.first?.value?.status ?? []).filter { UInt8(exactly: $0.channel) != nil }
                } else {
                    channels = [ChannelStatus(channel: 0, name: info.DevInfo.name, online: 1, typeInfo: info.DevInfo.model, uid: nil, sleep: 0)]
                }
                for ch in channels {
                    log.info("Channel \(ch.channel) name=\(ch.name ?? "<none>", privacy: .private) typeInfo=\(ch.typeInfo ?? "<nil>", privacy: .private) sleep=\(ch.sleep ?? 0) online=\(ch.online)")
                }
                // The camera was removed meanwhile.
                if Task.isCancelled { return .succeeded }
                connectionStage = .establishingPushChannel
                status = .connected
                if !onlyChecksLogin {
                    startEventPolling()
                    startBaichuanEvents()
                }
                // Baichuan handshake races in the background; flip
                // the stage to .connected immediately so the UI shows
                // a working live tile.
                connectionStage = .connected
                return .succeeded
            } catch {
                lastError = error
                let refused = await client.loginRefusal != nil
                if refused || Self.isAuthFailure(error) {
                    log.warning("connect attempt \(attempt) auth-failed; stopping retries")
                    return .authFailure(ConnectFailureMessage.classify(error))
                }
                let detail = ConnectErrorDetail.text(
                    request: request,
                    useHTTPS: credentials.useHTTPS || usingHTTPSFallback,
                    elapsed: ContinuousClock.now - started,
                    error: error
                )
                lastDetail = detail
                log.warning("connect attempt \(attempt) failed: \(detail, privacy: .public)")
                // Newer Reolink firmware (3.1.0.x, e.g. CX410) ships with the
                // plain-HTTP API disabled and only HTTPS reachable. When an
                // HTTP attempt is refused *at the port* (cannotConnectToHost),
                // transparently rebuild the transport over HTTPS:443 and retry
                // once before burning the rest of the attempt budget. GitHub
                // #76.
                if Self.suggestsClosedAPIPort(error), !credentials.useHTTPS, !usingHTTPSFallback {
                    upgradeTransportToHTTPS()
                    log.notice("HTTP API port refused; retrying over HTTPS:443")
                    // Even for a single attempt: the camera hasn't seen the login yet.
                    maxAttempts = max(maxAttempts, attempt + 1)
                    continue
                }
                if attempt >= maxAttempts { break }
                let backoff = policy.backoffSeconds(attempt: attempt)
                // Don't sleep past the overall deadline.
                let remaining = deadline.timeIntervalSinceNow
                let effective = max(0, min(backoff, remaining))
                if effective <= 0 { break }
                connectionStage = .retrying(after: effective, reason: ConnectFailureMessage.text(for: error))
                // safe: cancellation throw is the intended exit path.
                try? await sleep(.seconds(effective))
            }
        }
        // One Diagnostics Center record per failed connect, not per attempt, so
        // an offline camera doesn't crowd out everything else.
        if let lastDetail, !Task.isCancelled {
            recordError(.other("attempt \(attempt), \(lastDetail)"))
        }
        if Date() >= deadline {
            return .deadlineExceeded(lastError: lastError)
        }
        if let lastError {
            return .unreachable(lastError)
        }
        // Loop exited without an error captured (cancellation
        // before the first attempt produced one). Surface as
        // a deadline-exceeded with no error.
        return .deadlineExceeded(lastError: nil)
    }

    /// Whether the camera refuses the account or its password, so that trying
    /// again can't help and may lock the account. `CGIError.refusesLogin` has
    /// the codes and texts.
    ///
    /// "Login failed" (-7) isn't enough by itself: people saw "Authentication
    /// failed" at startup, and "Try Again" worked, because a hub that is
    /// starting up refuses right passwords for a moment. `CGIClient` counts
    /// those and sets `loginRefusal` at the second one. A dropped login, too
    /// many logins, a camera out of memory, and network errors are all worth
    /// another try.
    nonisolated static func isAuthFailure(_ error: any Error) -> Bool {
        (error as? ReolinkClientError)?.refusesLogin == true
    }

    /// Transport-level signal that the camera *answered* but refused the
    /// CGI port — i.e. its HTTP/HTTPS API is turned off — as opposed to the
    /// host being unreachable (timeout / no route / wrong IP). Newer
    /// Reolink firmware (3.1.0.x, e.g. CX410) ships these ports disabled by
    /// default with only Baichuan (9000) open, so a refused port is the
    /// strongest in-app signal that the user must re-enable HTTP/HTTPS on
    /// the device. `nonisolated` + pure so a regression test can pin the
    /// mapping without a live network. GitHub #76.
    nonisolated static func suggestsClosedAPIPort(_ error: any Error) -> Bool {
        if let urlError = error as? URLError {
            return urlError.code == .cannotConnectToHost
        }
        // `CGIClient.snapshotData` wraps transport errors; `login()` throws
        // the raw `URLError`. Handle both so the classifier is robust to the
        // call site the failure came from.
        if let reolink = error as? ReolinkClientError,
           case let .transport(inner) = reolink,
           let urlError = inner as? URLError {
            return urlError.code == .cannotConnectToHost
        }
        return false
    }

    /// Build the user-facing reason for a failed connect. Thin forwarder to the
    /// single source of truth (`ConnectFailureMessage`) so the connect path, the
    /// recordings path, and the auth path all word the same error identically.
    /// Keeps the camera's host and credentials out of the string (AGENTS.md §3)
    /// — the raw transport error is logged separately at `.public`. GitHub #76.
    nonisolated static func connectionFailureMessage(for error: any Error, bothWebPortsRefused: Bool = false) -> String {
        ConnectFailureMessage.text(for: error, bothWebPortsRefused: bothWebPortsRefused)
    }

    /// Rebuild the CGI control plane over HTTPS:443, preserving host and
    /// credentials. One-shot fallback when a plain-HTTP connect is refused
    /// at the port (newer Reolink firmware disables HTTP and leaves only
    /// HTTPS). Downstream features read `client.credentials`, so swapping
    /// the client switches the session's whole control plane; RTSP (554)
    /// and Baichuan (9000) ride the unchanged host. GitHub #76.
    private func upgradeTransportToHTTPS() {
        let https = CameraCredentials(
            host: credentials.host,
            port: 443,
            username: credentials.username,
            password: credentials.password,
            useHTTPS: true
        )
        usingHTTPSFallback = true
        // A new client would forget how often the password was refused.
        if streamURLs.credentials.useHTTPS { return }
        client = CGIClient(credentials: https, urlSession: urlSession, tlsPolicy: tlsPolicy, now: now)
        streamURLs = StreamURLs(credentials: https)
    }

    /// Last-resort connect path for cameras whose HTTP/HTTPS CGI API is off
    /// (newer Reolink firmware ships it disabled, leaving only Baichuan on
    /// port 9000 — GitHub #76). Reached only after *both* the plain-HTTP and
    /// the HTTPS:443 attempts were refused at the port, so it never runs for a
    /// camera the CGI path can reach — normal cameras are unaffected.
    ///
    /// Confirms reachability + credentials with a Baichuan login, then brings
    /// the session up in Baichuan control mode: live video rides RTSP:554 and
    /// motion/AI events ride the Baichuan push stream (both independent of
    /// CGI), and PTZ routes through `BaichuanClient.ptzControl`. Recording
    /// search and CGI snapshots degrade gracefully until their Baichuan
    /// equivalents land. Returns `true` when that settled the connect: the
    /// session is connected, or the camera refused the password.
    private func tryBaichuanControlFallback() async -> Bool {
        log.notice("HTTP and HTTPS refused; attempting Baichuan control over port 9000")
        connectionStage = .establishingPushChannel
        let creds = BaichuanCredentials(
            host: credentials.hostName,
            username: credentials.username,
            password: credentials.password
        )
        let probe = makeBaichuanClient(creds)
        let deviceName: String
        do {
            try await probe.connect()
            deviceName = try await probe.login()
            await client.loginWorked()
        } catch {
            await probe.close()
            log.warning("Baichuan control fallback failed: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            if case BaichuanError.loginFailed = error { baichuanAnswered = true }
            guard case BaichuanError.loginRefused = error else { return false }
            await client.refuseLogins()
            failRefused(.authRejected)
            return true
        }
        // Release the probe connection before `startBaichuanEvents` opens the
        // persistent one — Reolink caps concurrent Baichuan logins per
        // credential, so the two must not overlap.
        await probe.close()
        // The camera was removed meanwhile.
        if Task.isCancelled { return true }

        let (info, chans) = Self.baichuanFallbackState(deviceName: deviceName, fallbackName: entry.displayName)
        deviceInfo = info
        channels = chans
        usingBaichuanControl = true
        // Persist `.baichuan` so the next connect skips the 80/443 probes this
        // web-API-off camera will only refuse again (idempotent). GitHub #76.
        onControlTransportObserved?(.baichuan)
        status = .connected
        connectionStage = .connected
        // The Baichuan push stream carries motion/AI events; CGI polling stays
        // off (its requests would hit the same dead CGI port).
        if !onlyChecksLogin { startBaichuanEvents() }
        log.notice("Connected via Baichuan control plane (web API off)")
        return true
    }

    /// Build the minimal device/channel state for a Baichuan-only camera from
    /// its login reply. Single channel — NVRs / Home Hubs ship the web API on,
    /// so they don't reach this path. Pure + `nonisolated` so the mapping is
    /// unit-pinned. GitHub #76.
    nonisolated static func baichuanFallbackState(
        deviceName: String,
        fallbackName: String
    ) -> (DeviceInfo, [ChannelStatus]) {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = !trimmed.isEmpty
            ? trimmed
            : (fallbackName.isEmpty ? "Camera" : fallbackName)
        let info = DeviceInfo(name: name, channelNum: 1)
        let channel = ChannelStatus(channel: 0, name: name, online: 1, typeInfo: nil)
        return (info, [channel])
    }

    public func disconnect() async {
        connectTask?.cancel()
        connectTask = nil
        connectGeneration += 1
        pollManager.stop()
        baichuanTask?.cancel()
        baichuanTask = nil
        batteryTask?.cancel()
        batteryTask = nil
        comeBackTask?.cancel()
        comeBackTask = nil
        if let baichuanClient {
            await baichuanClient.close()
        }
        baichuanClient = nil
        await client.logout()
        status = .disconnected
        connectionStage = .idle
        connectionAttempt = 0
        usingBaichuanControl = false
    }

    /// Opens the proprietary Baichuan TCP connection on port 9000, logs in
    /// with the same credentials, and subscribes to live alarm-event pushes.
    /// AI events are appended to `aiEventLog` for the recordings view to
    /// match against by timestamp.
    ///
    /// Auto-retries on failure with bounded backoff. Reolink hubs cap
    /// concurrent Baichuan logins per credential — if another instance
    /// of the app on a different device is connected first, the second
    /// login fails. The retry loop covers that, plus brief network
    /// blips and hub reboots, so pushes resume automatically without
    /// the user having to reconnect. A refused password ends it, and it
    /// starts again with the session.
    private func startBaichuanEvents() {
        baichuanTask?.cancel()
        baichuanTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Baichuan rides the same TCP path as CGI, so reusing the
            // session's credentials keeps the two control planes in
            // sync.
            let creds = BaichuanCredentials(
                host: self.credentials.hostName,
                username: self.credentials.username,
                password: self.credentials.password
            )
            var backoffSeconds: UInt64 = 2
            let maxBackoffSeconds: UInt64 = 60
            var refusals = 0
            while !Task.isCancelled, self.status == .connected {
                let client = self.makeBaichuanClient(creds)
                self.baichuanClient = client
                do {
                    try await client.connect()
                    let deviceName = try await client.login()
                    log.notice("Baichuan login OK device=\(deviceName, privacy: .private)")
                    backoffSeconds = 2
                    refusals = 0
                    // 0.7.0 Phase 4b — opportunistically capture
                    // the camera UID. Only fetched when we don't
                    // already have one stored AND haven't already
                    // captured it this session; `fetchUID` returns
                    // "" on failure, which we treat as "try again
                    // next login" rather than persisting an empty
                    // string. Never blocks the event stream
                    // below.
                    if !self.uidCapturedThisSession, self.entry.uid == nil {
                        let uid = await client.fetchUID()
                        if !uid.isEmpty {
                            self.onUIDObserved?(uid)
                            self.uidCapturedThisSession = true
                        }
                    }
                    // Spin up the battery-info reader alongside alarm
                    // events. Both consume the same unsolicited push
                    // stream — the hub multiplexes msgID=33 (motion)
                    // and msgID=252 (battery) on a single TCP
                    // connection it already gave us.
                    self.startBatterySubscriber(client: client)
                    let events = try await client.subscribeToAlarmEvents()
                    for await event in events {
                        self.recordAIEvent(event)
                    }
                    // Stream finished cleanly (Baichuan TCP dropped).
                    // Fall through to the retry below.
                    log.notice("Baichuan alarm stream ended; will retry in \(backoffSeconds, privacy: .public)s")
                } catch {
                    log.warning("Baichuan task error (retrying in \(backoffSeconds, privacy: .public)s): \(ConnectErrorDetail.codes(for: error), privacy: .public)")
                    if case BaichuanError.loginRefused = error {
                        refusals += 1
                        if refusals == 2 { await self.checkRefusedPassword() }
                    }
                }
                // Tear down the failed client before sleeping so the
                // next iteration starts fresh. Skips the wait if the
                // session has since been disconnected.
                await client.close()
                if self.status != .connected || Task.isCancelled { break }
                // safe: cancellation throw is the intended exit path.
                try? await self.sleep(.seconds(Double(backoffSeconds)))
                backoffSeconds = min(maxBackoffSeconds, backoffSeconds * 2)
            }
            // A canceled loop may end after a new one has put its client here.
            if !Task.isCancelled { self.baichuanClient = nil }
        }
    }

    /// Baichuan refused the password twice. If the web API still takes it, the
    /// password isn't the problem and the event loop may go on.
    func checkRefusedPassword() async {
        if !usingBaichuanControl {
            await client.logout()
            // safe: the client remembers a refusal, and any other error proves nothing.
            if (try? await client.login()) != nil { return }
        }
        // Not a second time: each refusal makes the rest longer.
        if await client.loginRefusal == nil { await client.refuseLogins() }
        _ = await endIfLoginRefused()
    }

    /// Ends a session whose password the camera refuses, so the person gets to
    /// know and nothing keeps trying while it rests.
    private func endIfLoginRefused() async -> Bool {
        guard let refusal = await client.loginRefusal else { return false }
        if status == .connected {
            log.warning("The camera refuses the login; ending the session")
            failRefused(ConnectFailureMessage.classify(refusal))
        }
        return true
    }

    private func startBatterySubscriber(client: BaichuanClient) {
        batteryTask?.cancel()
        batteryTask = Task { @MainActor [weak self] in
            let stream = await client.subscribeToBatteryInfo()
            for await info in stream {
                guard let self else { return }
                let prior = self.batteryByChannel[info.channelID]
                self.batteryByChannel[info.channelID] = info
                // Log transitions to make low-battery diagnosis easy without
                // spamming on every push (~once per few seconds per cam).
                if prior?.percent != info.percent {
                    log.info("Battery ch=\(info.channelID) \(info.percent)% \(info.chargeStatus, privacy: .private)\(info.isPluggedIn ? " [plugged]" : "")")
                }
            }
        }
    }

    private func recordAIEvent(_ event: BaichuanEvent) {
        missedEvents.heard(at: now())
        let aiTag: String? = {
            if case let .ai(tag) = event.kind { return tag }
            return nil
        }()
        let entry = TimestampedAIEvent(
            timestamp: Date(),
            channelID: Int(event.channelID),
            kind: event.kind,
            aiTag: aiTag
        )
        aiEventLog.insert(entry, at: 0)
        if aiEventLog.count > Self.eventLogCapacity {
            aiEventLog.removeLast(aiEventLog.count - Self.eventLogCapacity)
        }
        // Reflect into the live indicator maps so the sidebar dots update.
        switch event.kind {
        case .motionStart:
            motionState[Int(event.channelID)] = true
        case .motionStop:
            motionState[Int(event.channelID)] = false
        case .ai:
            aiTriggered[Int(event.channelID)] = true
        case .other:
            break
        }
        // Publish onto the API event bus (the /v1/events SSE stream) in
        // addition to the notification gateway below. `.other` events carry no
        // user-facing motion/AI semantics, so they're skipped here.
        let busKind: MotionEventStream.Event.Kind?
        switch event.kind {
        case .motionStart: busKind = .motionStart
        case .motionStop: busKind = .motionStop
        case .ai(let tag): busKind = .ai(tag)
        case .other: busKind = nil
        }
        if let busKind {
            let busEvent = MotionEventStream.Event(
                cameraID: self.entry.id,
                channel: Int(event.channelID),
                kind: busKind,
                timestamp: entry.timestamp
            )
            Task { await MotionEventStream.shared.publish(busEvent) }
        }
        // Fan the event out to the shared notification gateway. The
        // notifier itself decides whether to actually post (enabled,
        // permission, throttle, per-kind preferences) — we always hand it
        // the event so the user only has to configure once and every
        // device with a session forwards into the same pipeline.
        let channelID = Int(event.channelID)
        let cameraName = alertName(channel: channelID)
        // The cameraID we pass to `EventNotifier.notify` is the user-
        // visible camera UUID (i.e. the `CameraEntry.id` this session
        // is bound to), NOT the timestamped event's UUID. Notification
        // tap routing looks up the camera by this ID; using the
        // per-event UUID — as a previous version of this code did —
        // made every notification tap land on a nonexistent camera.
        let cameraID = self.entry.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            let snap = await self.snapshotURL(channel: channelID)
            await EventNotifier.shared.notify(
                event: event,
                cameraID: cameraID,
                cameraName: cameraName,
                snapshotURL: snap,
                receivedAt: entry.timestamp
            )
        }
    }

    public func ptz(channel: Int, op: PtzOp, speed: Int = 32, presetID: Int? = nil) async {
        await ptzSender.send(op, to: channel) { [self] in
            if usingBaichuanControl {
                // CGI is off — drive PTZ over the Baichuan control plane. Presets
                // aren't wired over Baichuan yet; directional / zoom / focus / stop
                // all work. GitHub #76.
                try await baichuanClient?.ptzControl(channel: UInt8(clamping: channel), op: op)
            } else {
                try await client.sendIgnoringValue(Commands.ptzCtrl(channel: channel, op: op, speed: speed, id: presetID))
            }
        }
    }

    /// Which controls the camera on this channel needs. All of them until `loadAbility`
    /// has an answer.
    func moves(channel: Int) -> CameraMoves {
        CameraMoves(ptzType: ability?.channelCapability("ptzType", channel: channel)?.ver)
    }

    /// Asks once per connection, for all channels.
    func loadAbility() async {
        guard ability == nil, status == .connected, !usingBaichuanControl else { return }
        // safe: without an answer every control is there.
        ability = try? await client.send(
            Commands.getAbility(username: credentials.username), as: AbilityEnvelope.self
        ).Ability
    }

    public func snapshotURL(channel: Int) async -> URL? {
        // The CGI snapshot endpoint is off in Baichuan control mode; callers
        // (notifications, preview tiles) treat nil as "no still available".
        // The same goes for a session without a login: a still is background
        // work, so it waits for the next command to log in. The demo has its own.
        guard sample == nil, !usingBaichuanControl, let token = await client.currentToken?.name else { return nil }
        return streamURLs.snapshot(channel: channel, token: token)
    }

    /// The address of a recording that the person asked for. Logs in if it must,
    /// so background work uses `currentToken` instead. The player asks for more of
    /// a long recording while it plays, so the login has to last for a while.
    public func recordingURL(source: String, length: TimeInterval = 0) async throws -> URL {
        if let sample {
            guard let video = sample.video(ofClip: source) else { throw URLError(.fileDoesNotExist) }
            return video
        }
        // Half as long again, for pauses.
        let token = try await client.login(lasting: max(30 * 60, length * 1.5)).name
        return streamURLs.recordingDownload(source: source, token: token)
    }

    func recordingURL(of file: SearchFile) async throws -> URL {
        let length = file.startDate.flatMap { file.endDate?.timeIntervalSince($0) }
        return try await recordingURL(source: file.name, length: length ?? 0)
    }

    /// The address of a recording to take its picture from. That is background work,
    /// so it never logs in: nil without a login, in Baichuan control mode, and in the demo.
    func clipPictureURL(of file: SearchFile) async -> URL? {
        guard sample == nil, !usingBaichuanControl, let token = await client.currentToken?.name else { return nil }
        return streamURLs.recordingDownload(source: file.name, token: token)
    }

    /// Temporarily stop low-priority background CGI polling while a
    /// user-initiated request runs. Recording searches, OSD writes,
    /// and similar foreground actions should not sit behind per-
    /// channel motion-state polling on busy hubs.
    ///
    /// 0.6.0 Slice 14 — delegates to `PollManager.pausingBackground
    /// Polling` which owns the depth counter + cancel/resume.
    public func withBackgroundPollingPaused<T: Sendable>(
        _ operation: @MainActor () async throws -> T
    ) async throws -> T {
        // `throws` rather than `rethrows` because the underlying
        // PollManager method is `throws` unconditionally — `rethrows`
        // can't see through the indirection. Net behaviour is the
        // same: the body's error is forwarded.
        try await pollManager.pausingBackgroundPolling(operation)
    }

    /// Non-throwing convenience used by call sites whose body returns
    /// a `Result`-like enum and never `throws` (e.g. the
    /// `RecordingsDataSource.search` adapter, which already wraps
    /// network errors into `RecordingsSearchOutcome.failure`).
    public func withBackgroundPollingPausedNoThrow<T: Sendable>(
        _ operation: @MainActor () async -> T
    ) async -> T {
        await pollManager.pausingBackgroundPolling(operation)
    }

    /// Authoritative "is this a battery-powered camera" check. The hub
    /// pushes msg 252 (`batteryInfoList`) for every paired battery cam, so
    /// presence of an entry in `batteryByChannel` is ground truth. We fall
    /// back to the `typeInfo` string heuristic for the moment between
    /// session connect and the first push.
    public func isBatteryPowered(channel: Int) -> Bool {
        if batteryByChannel[channel] != nil { return true }
        return channels.first(where: { $0.channel == channel })?.isBatteryPowered ?? false
    }

    /// True when the channel is either battery-powered (which implies
    /// it sleeps between motion events) or currently asleep. Used by
    /// preview-mode tiles to decide whether to nudge the camera awake
    /// via Baichuan before hitting `cmd=Snap`.
    public func isBatteryPoweredOrAsleep(channel: Int) -> Bool {
        if isBatteryPowered(channel: channel) { return true }
        return channels.first(where: { $0.channel == channel })?.isAsleep ?? false
    }

    /// Optional manual override consulted before the heuristic. When the
    /// hub's `GetChannelstatus` returns `typeInfo: nil` for paired cameras
    /// (common on Home Hub Pro firmware), the user can flip a toggle in
    /// channel settings to force dual-lens rendering. This closure is set
    /// up from `ContentView` at session-binding time.
    public var dualLensOverride: (@MainActor (Int) -> Bool)?

    /// 0.7.0 Phase 4b — back-channel from the session to the
    /// store so a freshly-fetched Reolink UID can be
    /// persisted to `cameras.json` without the session itself
    /// taking a hard reference to `CameraStore`. Wired in
    /// `CameraStore.session(for:)`, mirrored on the same pattern
    /// as `dualLensOverride`. Idempotent on the store side, so
    /// invoking it on every successful login (rather than only
    /// the first one) doesn't thrash iCloud sync.
    public var onUIDObserved: (@MainActor (String) -> Void)?

    /// 0.9.0 A4 — back-channel from the session to the store so the control
    /// plane that actually connected (notably `.baichuan` after a web-API-off
    /// fallback) is persisted to `cameras.json`. Mirrors `onUIDObserved`; wired
    /// in `CameraStore.session(for:)`; idempotent on the store side. GitHub #76.
    public var onControlTransportObserved: (@MainActor (ControlTransport) -> Void)?

    /// Authoritative "does this camera have two physical lenses on one
    /// stream" check. Checks the user-supplied manual override first, then
    /// the `typeInfo` heuristic on `ChannelStatus`.
    public func isDualLens(channel: Int) -> Bool {
        if dualLensOverride?(channel) == true { return true }
        guard let ch = channels.first(where: { $0.channel == channel }) else { return false }
        return ch.isDualLens
    }

    private func startEventPolling() {
        // 0.6.0 Slice 14 — delegated to PollManager. The manager's
        // initial-delay + adaptive interval + shouldContinue gate
        // mirror the previous inline behaviour exactly.
        pollManager.start()
    }

    func pollOnce() async {
        for ch in liveChannels where ch.isOnline && !Task.isCancelled {
            // safe: best-effort capability probe. Failure → keep the
            // last-known state for this channel; the next poll retries
            // and a persistent failure is already surfaced by the
            // session's connection-stage machinery.
            let md = try? await client.send(Commands.getMdState(channel: ch.channel), as: MotionStateValue.self)
            if let md {
                motionState[ch.channel] = md.isTriggered
            }
            guard await canGoOnPolling() else { return }
            // safe: same as above for AI state.
            let ai = try? await client.send(Commands.getAiState(channel: ch.channel), as: AIStateValue.self)
            if let ai {
                aiTriggered[ch.channel] = ai.anyTriggered
            }
            if md != nil || ai != nil, missedEvents.polled(
                channel: ch.channel, isMoving: md?.isTriggered == true || ai?.anyTriggered == true, at: now()
            ) {
                log.notice("Motion without an event; starting the event connection over")
                // The event loop connects again.
                await baichuanClient?.close()
            }
            guard await canGoOnPolling() else { return }
        }
    }

    /// A failed login ends the round, so a camera that is starting up gets its
    /// second try at the next poll and not right away.
    private func canGoOnPolling() async -> Bool {
        if await endIfLoginRefused() { return false }
        let token = await client.currentToken
        return token != nil && !Task.isCancelled
    }
}
