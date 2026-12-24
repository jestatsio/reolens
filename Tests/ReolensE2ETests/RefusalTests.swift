import Foundation
import ReolinkBaichuan
import Synchronization
import Testing
@testable import AppShared
@testable import ReolinkAPI

extension EndToEndTests {
    /// What the app does when a camera refuses a command or a login. A dropped
    /// login gets one new one. A refused password must not be tried again and
    /// again: cameras lock the account after a few wrong ones.
    ///
    /// Nested in `EndToEndTests`, so it takes turns with its other tests: they
    /// share `MockURLProtocol.server`. No session here may fail in a way that
    /// isn't a refused login, because that writes to the Diagnostics Center.
    @Suite("Refusals", .timeLimit(.minutes(1)))
    @MainActor
    struct Refusals {
        typealias Reply = MockReolinkServer.Reply

        private let camera = MockReolinkServer()
        private let urlSession: URLSession
        private let credentials = CameraCredentials(
            host: "192.0.2.30", port: 80, username: "admin", password: "hunter2"
        )
        private let client: CGIClient
        private let clock = TestClock()

        init() {
            MockURLProtocol.server = camera
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [MockURLProtocol.self]
            urlSession = URLSession(configuration: config)
            client = CGIClient(credentials: credentials, urlSession: urlSession, now: clock.now)
        }

        // MARK: - A dropped login

        /// The three ways a request reaches the camera.
        enum Path: String, CaseIterable, Sendable {
            case typed = "GetDevInfo", raw = "GetChannelstatus", picture = "Snap"
        }

        private func ask(_ path: Path) async throws {
            switch path {
            case .typed: try await client.sendIgnoringValue(Commands.getDevInfo())
            case .raw: _ = try await client.sendCapturingRaw(Commands.getChannelStatus())
            case .picture: _ = try await client.snapshotData(channel: 0)
            }
        }

        @Test("A dropped login: log in again and retry once", arguments: Path.allCases, [
            Refusal(-6, "please login first"),
            Refusal(-6, nil),
            Refusal(-21, "token error"),
            Refusal(-1, "Please Login First"),
            // A Home Hub Pro sends this one.
            Refusal(-10, nil),
            Refusal(-10, ""),
        ])
        func logsInAgain(path: Path, refusal: Refusal) async throws {
            await camera.answer(path.rawValue, with: refusal.reply(to: path.rawValue))
            try await ask(path)
            await expectRequests(["Login", "\(path.rawValue) tok-1", "Login", "\(path.rawValue) tok-2"])
        }

        @Test("Any other refusal costs no login", arguments: Path.allCases, [
            // Some cameras answer one command this way every time.
            Refusal(-10, "protocol error"),
            Refusal(-100, "test failed"),
            Refusal(-105, "too many logins"),
            Refusal(-9, "not support"),
            Refusal(-1, nil),
        ])
        func noNewLogin(path: Path, refusal: Refusal) async throws {
            await camera.alwaysAnswer(path.rawValue, with: refusal.reply(to: path.rawValue))
            if path == .raw {
                try await ask(path)   // the caller reads the refusal itself
            } else {
                let error = await #expect(throws: ReolinkClientError.self) { try await ask(path) }
                guard case .commandFailed(_, let reason) = error else {
                    Issue.record("expected the camera's refusal")
                    return
                }
                #expect(reason.rspCode == refusal.rspCode)
            }
            await expectRequests(["Login", "\(path.rawValue) tok-1"])
        }

        @Test("A camera that keeps refusing gets one retry, not more", arguments: Path.allCases)
        func retriesOnce(path: Path) async throws {
            await camera.alwaysAnswer(path.rawValue, with: .refused(path.rawValue, -6, "please login first"))
            try? await ask(path)
            await expectRequests(["Login", "\(path.rawValue) tok-1", "Login", "\(path.rawValue) tok-2"])
        }

        @Test("An answer that can't be read costs no login", arguments: [Path.raw, .picture])
        func unreadable(path: Path) async throws {
            await camera.alwaysAnswer(path.rawValue, with: .text("<html>please login first</html>"))
            if path == .raw {
                try await ask(path)
            } else {
                // Not a picture either, so it must not be passed on as one.
                await #expect(throws: ReolinkClientError.self) { try await ask(path) }
            }
            await expectRequests(["Login", "\(path.rawValue) tok-1"])
        }

        @Test("Logging out never logs in")
        func logout() async throws {
            _ = try await client.login()
            await camera.alwaysAnswer("Logout", with: .refused("Logout", -6, "please login first"))
            await client.logout()
            await expectRequests(["Login", "Logout tok-1"])
        }

        @Test("Logging out with a login that has run out sends nothing")
        func logoutExpired() async throws {
            await camera.answer("Login", with: .text(
                #"[{"cmd":"Login","code":0,"value":{"Token":{"leaseTime":1,"name":"short"}}}]"#
            ))
            _ = try await client.login()
            await client.logout()
            await expectRequests(["Login"])
        }

        // MARK: - A refused password, in the client

        @Test("These stop the logins at once", arguments: [
            Refusal(-27, "invalid user"),
            Refusal(-501, "user locked"),
            Refusal(-503, "invalid user name"),
            Refusal(-504, "invalid password"),
            Refusal(-506, "account locked"),
            Refusal(-507, nil),
            Refusal(-7, "password wrong"),
            Refusal(-1, "Invalid User"),
            Refusal(-7, "Login has been locked, try again in 5 minutes"),
        ])
        func stopsAtOnce(refusal: Refusal) async {
            await camera.alwaysAnswer("Login", with: refusal.reply(to: "Login"))
            await tryLogins(4)
            await expectRequests(["Login"])
        }

        @Test("HTTP 401 and 403 stop the logins at once", arguments: [401, 403])
        func stopsOnHTTP(status: Int) async {
            await camera.alwaysAnswer("Login", with: .text("", status: status))
            await tryLogins(4)
            await expectRequests(["Login"])
        }

        @Test("\"login failed\" stops the logins the second time", arguments: [
            Refusal(-7, "login failed"), Refusal(-7, nil), Refusal(-1, "Login Failed"),
        ])
        func stopsOnSecondFailure(refusal: Refusal) async {
            await camera.alwaysAnswer("Login", with: refusal.reply(to: "Login"))
            await tryLogins(4)
            await expectRequests(["Login", "Login"])
        }

        @Test("A login that works starts the count again")
        func successResetsCount() async throws {
            let failed = Reply.refused("Login", -7, "login failed")
            await camera.answer("Login", with: failed)
            await tryLogins(1)
            _ = try await client.login()

            // The camera restarts: it drops the login, then refuses one more.
            await camera.answer("GetDevInfo", with: .refused("GetDevInfo", -6, "please login first"))
            await camera.answer("Login", with: failed)
            try? await ask(.typed)
            try await ask(.typed)
            await expectRequests([
                "Login", "Login", "GetDevInfo tok-1", "Login", "Login", "GetDevInfo tok-2",
            ])
        }

        @Test("Ordinary errors don't stop the logins", arguments: [
            Refusal(-14, "malloc error"), Refusal(-5, "max session"), Refusal(-105, "too many logins"),
            Refusal(-8, "timeout"), Refusal(-10, "protocol error"),
        ])
        func ordinaryErrors(refusal: Refusal) async {
            await camera.alwaysAnswer("Login", with: refusal.reply(to: "Login"))
            await tryLogins(4)
            await expectRequests(["Login", "Login", "Login", "Login"])
        }

        // MARK: - An hour later

        @Test("A refused password gets one login every hour", arguments: [
            (Refusal(-504, "invalid password"), Refusal(-504, "invalid password")),
            // Any refusal starts the next hour, also one "login failed".
            (Refusal(-506, "account locked"), Refusal(-7, "login failed")),
        ])
        func oneLoginAnHour(first: Refusal, then: Refusal) async {
            await camera.alwaysAnswer("Login", with: then.reply(to: "Login"))
            await camera.answer("Login", with: first.reply(to: "Login"))
            await tryLogins(3)
            for logins in 1...3 {
                clock.advance(by: .seconds(3599))
                await tryLogins(3)
                await expectRequests(Array(repeating: "Login", count: logins))
                clock.advance(by: .seconds(1))
                await tryLogins(3)
                await expectRequests(Array(repeating: "Login", count: logins + 1))
            }
        }

        @Test("A login that works after an hour clears everything")
        func acceptedAfterAnHour() async throws {
            await camera.answer("Login", with: .refused("Login", -504, "invalid password"))
            await tryLogins(1)
            clock.advance(by: .seconds(3600))
            // Two at the same moment share the one login.
            async let one = client.login().name
            async let two = client.login().name
            #expect(try await [one, two] == ["tok-1", "tok-1"])

            // So one "login failed" doesn't stop the logins.
            await camera.answer("GetDevInfo", with: .refused("GetDevInfo", -6, "please login first"))
            await camera.answer("Login", with: .refused("Login", -7, "login failed"))
            try? await ask(.typed)
            try await ask(.typed)
            await expectRequests([
                "Login", "Login", "GetDevInfo tok-1", "Login", "Login", "GetDevInfo tok-2",
            ])
        }

        @Test("The Mac hub gets a refused camera and its events back by itself", arguments: [
            nil, ControlTransport.baichuan,
        ])
        func hubComesBack(transport: ControlTransport?) async {
            await camera.alwaysAnswer("Login", with: .refused("Login", -504, "invalid password"))
            let baichuan = BaichuanLogins(accepted: 0)
            let session = makeSession(transport: transport)
            session.makeBaichuanClient = baichuan.makeClient
            let hub = HubEngine(host: OneCamera(session: session), sweepInterval: .seconds(3600))
            func logins() async -> Int {
                if transport == .baichuan { await baichuan.count } else { await camera.requests.count { $0 == "Login" } }
            }

            // The hub asks every minute.
            for _ in 0..<2 { await hub.reconcile() }
            for refused in 1...2 {
                #expect(await logins() == refused)
                clock.advance(by: .seconds(3599))
                await hub.reconcile()
                #expect(await logins() == refused)
                clock.advance(by: .seconds(1))
                if refused == 2 { break }
                for _ in 0..<2 { await hub.reconcile() }
            }
            #expect(session.status == .error(ConnectFailureMessage.text(for: .authRejected)))

            await camera.alwaysAnswer("Login", with: nil)
            await baichuan.acceptFromNowOn()
            await hub.reconcile()
            #expect(session.status == .connected)
            await wait { await baichuan.subscriptions > 0 }
            await session.disconnect()
        }

        private func tryLogins(_ count: Int) async {
            for _ in 0..<count {
                await #expect(throws: ReolinkClientError.self) { try await client.login() }
            }
        }

        // MARK: - A refused password, in a session

        private let quick = ConnectRetryPolicy(
            maxAttempts: 4, baseSeconds: 0.001, maxBackoffSeconds: 0.001, jitterFraction: 0
        )

        private func makeSession(transport: ControlTransport? = nil) -> CameraSession {
            var entry = CameraEntry(displayName: "Porch", host: credentials.host, port: 80, username: "admin")
            entry.controlTransport = transport
            return CameraSession(entry: entry, credentials: credentials, urlSession: urlSession, now: clock.now)
        }

        @Test("A wrong password costs two logins at most, and nothing tries again by itself", arguments: [
            (Refusal(-7, "login failed"), 2),
            (Refusal(-7, "password wrong"), 1),
            (Refusal(-504, "invalid password"), 1),
        ])
        func wrongPassword(refusal: Refusal, logins: Int) async {
            await camera.alwaysAnswer("Login", with: refusal.reply(to: "Login"))
            let session = makeSession()
            // The Mac hub calls this every minute, the Local API for every request.
            for _ in 0..<3 { await session.connect(policy: quick) }
            await expectRequests(Array(repeating: "Login", count: logins))
            guard case .error(let message) = session.status else {
                Issue.record("expected an error, got \(session.status)")
                return
            }
            #expect(message.contains("Settings → Cameras"))
        }

        @Test("Try Again does try again")
        func tryAgain() async {
            await camera.alwaysAnswer("Login", with: .refused("Login", -504, "invalid password"))
            let session = makeSession()
            await session.connect(policy: quick)
            await session.reconnect()
            await expectRequests(["Login", "Login"])
        }

        @Test("A camera that refuses once while it starts up gets a second login")
        func startingUp() async {
            await camera.answer("Login", with: .refused("Login", -7, "login failed"))
            // Ends the connect here, before it opens the event connection.
            await camera.alwaysAnswer("GetDevInfo", with: .text("", status: 403))
            await makeSession().connect(policy: quick)
            await expectRequests(["Login", "Login", "GetDevInfo tok-1"])
        }

        @Test("A password changed on the camera ends the session at the next poll")
        func changedPassword() async {
            await camera.alwaysAnswer("Login", with: .refused("Login", -504, "invalid password"))
            let session = makeSession()
            session.channels = (0..<4).map {
                ChannelStatus(channel: $0, name: "Camera \($0)", online: 1, typeInfo: nil, uid: nil, sleep: 0)
            }
            session.status = .connected
            await session.pollOnce()
            // One login for eight questions, and the person gets to know.
            await expectRequests(["Login"])
            #expect(session.status != .connected)
        }

        @Test("A session that was working comes back by itself, also without a hub")
        func comesBack() async {
            await camera.alwaysAnswer("Login", with: .refused("Login", -504, "invalid password"))
            let baichuan = BaichuanLogins(accepted: .max)
            let session = makeSession()
            session.makeBaichuanClient = baichuan.makeClient
            let hours = hoursPass(for: session)
            session.channels = [ChannelStatus(channel: 0, name: "Porch", online: 1, typeInfo: nil, uid: nil, sleep: 0)]
            session.status = .connected
            await session.pollOnce()
            await expectRequests(["Login"])

            // The first hour ends with another refusal, the second one with a login.
            hours.yield()
            await wait { await camera.requests.count == 2 }
            await camera.alwaysAnswer("Login", with: nil)
            hours.yield()
            await wait { await baichuan.subscriptions > 0 }
            #expect(session.status == .connected)
            await expectRequests(["Login", "Login", "Login", "GetDevInfo tok-1", "GetChannelstatus tok-1"])
            await session.disconnect()
        }

        // MARK: - A refused password, over Baichuan

        @Test("Baichuan: a refused password ends the connect, with no login over the web API")
        func baichuanRefuses() async {
            let baichuan = BaichuanLogins(accepted: 0)
            // So that a connect that goes on anyway ends without a record.
            await camera.alwaysAnswer("Login", with: .text("", status: 403))
            let session = makeSession(transport: .baichuan)
            session.makeBaichuanClient = baichuan.makeClient
            for _ in 0..<3 { await session.connect(policy: quick) }
            #expect(await baichuan.count == 1)
            await expectRequests([])
            #expect(session.status == .error(ConnectFailureMessage.text(for: .authRejected)))
        }

        @Test("Baichuan: the event connection stops at the second refusal, and comes back after an hour")
        func baichuanEvents() async {
            let baichuan = BaichuanLogins(accepted: 1)
            let session = makeSession(transport: .baichuan)
            session.makeBaichuanClient = baichuan.makeClient
            let hours = hoursPass(for: session)
            await session.connect(policy: quick)
            #expect(session.usingBaichuanControl)
            let events = session.baichuanTask
            // Without the cancel, a loop that never stops would hang the run.
            await withTaskCancellationHandler { await events?.value } onCancel: { events?.cancel() }
            #expect(await baichuan.count == 3)
            #expect(session.status == .error(ConnectFailureMessage.text(for: .authRejected)))

            // An hour later the camera takes the password again: once to connect, once for events.
            await baichuan.acceptFromNowOn()
            hours.yield()
            await wait { await baichuan.subscriptions > 0 }
            #expect(await baichuan.count == 5)
            #expect(session.status == .connected)
            await expectRequests([])
            await session.disconnect()
        }

        @Test("Baichuan: the web API settles whether a refused password is wrong", arguments: [
            (nil, true, ConnectionStatus.connected),
            (Reply.refused("Login", -7, "login failed"), true, .error(ConnectFailureMessage.text(for: .authRejected))),
            (Reply.refused("Login", -506, "account locked"), true, .error(ConnectFailureMessage.text(for: .accountLocked))),
            // No answer: ask again at the next refusal.
            (Reply.text("", status: 500), false, .connected),
        ])
        func webAPISettles(reply: Reply?, settled: Bool, status: ConnectionStatus) async {
            if let reply { await camera.alwaysAnswer("Login", with: reply) }
            let session = makeSession()
            session.status = .connected
            #expect(await session.checkRefusedPassword() == settled)
            await expectRequests(["Login"])
            #expect(session.status == status)
        }

        // MARK: - Pictures

        @Test("A picture's address never carries the password")
        func pictureAddress() async throws {
            let session = makeSession()
            #expect(await session.snapshotURL(channel: 0) == nil)
            _ = try await session.client.login()
            let url = try #require(await session.snapshotURL(channel: 0)).absoluteString
            #expect(url.contains("token=tok-1"))
            #expect(!url.contains("admin") && !url.contains("hunter2"))
        }

        @Test("A preview keeps the last picture when the camera sends something else")
        func previewKeepsLastPicture() async throws {
            let service = CameraPreviewService(urlSession: urlSession)
            let id = UUID()
            let session = makeSession()
            _ = try await session.client.login()
            let url = try #require(await session.snapshotURL(channel: 0))

            #expect(await service.refresh(snapshotURL: url, cameraID: id, channel: 0) == MockReolinkServer.jpeg)
            await camera.alwaysAnswer("Snap", with: .refused("Snap", -6, "please login first"))
            #expect(await service.refresh(snapshotURL: url, cameraID: id, channel: 0) == nil)
            #expect(service.cachedData(cameraID: id, channel: 0) == MockReolinkServer.jpeg)
            await service.purge(cameraID: id)
            // A preview is background work, so it doesn't log in.
            await expectRequests(["Login", "Snap tok-1", "Snap tok-1"])
        }

        // MARK: - Helpers

        /// Ends with the time limit too, so that a session that never comes back fails the test.
        private func wait(until isTrue: () async -> Bool) async {
            while await !isTrue(), !Task.isCancelled { await Task.yield() }
            #expect(await isTrue())
        }

        /// The session's long waits end when the test says so.
        private func hoursPass(for session: CameraSession) -> AsyncStream<Void>.Continuation {
            let (hours, continuation) = AsyncStream<Void>.makeStream()
            session.sleep = { [clock] duration in
                for await _ in hours { break }
                try Task.checkCancellation()
                clock.advance(by: duration)
            }
            return continuation
        }

        private func expectRequests(_ expected: [String], sourceLocation: SourceLocation = #_sourceLocation) async {
            let requests = await camera.requests
            #expect(requests == expected, sourceLocation: sourceLocation)
        }
    }

    struct Refusal: Sendable, CustomTestStringConvertible {
        let rspCode: Int
        let detail: String?

        init(_ rspCode: Int, _ detail: String?) {
            self.rspCode = rspCode
            self.detail = detail
        }

        func reply(to cmd: String) -> MockReolinkServer.Reply { .refused(cmd, rspCode, detail) }
        var testDescription: String { "\(rspCode) \(detail ?? "without a detail")" }
    }
}

private final class TestClock: Sendable {
    private let time = Mutex(ContinuousClock.now)

    @Sendable func now() -> ContinuousClock.Instant { time.withLock { $0 } }
    func advance(by duration: Duration) { time.withLock { $0 += duration } }
}

@MainActor
private final class OneCamera: HubCameraHosting {
    private let session: CameraSession

    init(session: CameraSession) { self.session = session }

    var hostableCameraList: [HubCameraDescriptor] { [.init(id: session.entry.id, displayName: "Porch")] }
    func hasCredentials(for id: UUID) -> Bool { true }
    func connectionStatus(for id: UUID) -> ConnectionStatus? { session.status }
    func connectCamera(_ id: UUID) async { await session.connect() }
    func disconnectCamera(_ id: UUID) async { await session.disconnect() }
}

/// A camera's Baichuan side: accepts the first logins, then refuses the password.
private actor BaichuanLogins {
    private var accepted: Int
    private(set) var count = 0
    private(set) var subscriptions = 0

    init(accepted: Int) { self.accepted = accepted }

    func acceptFromNowOn() { accepted = .max }
    private func subscribed() { subscriptions += 1 }

    nonisolated func makeClient(_ credentials: BaichuanCredentials) -> BaichuanClient {
        BaichuanClient(credentials: credentials, transport: Connection(logins: self))
    }

    private func login() -> UInt16 {
        count += 1
        return count <= accepted ? 200 : 401
    }

    private struct Connection: BcMessageTransport {
        let logins: BaichuanLogins

        func connect() async throws {}
        func close() async {}
        func subscribe() async -> AsyncStream<BcMessage> { AsyncStream { $0.finish() } }
        func nextMessageNumber() async -> UInt16 { 0 }
        func currentCipher() async -> BcCipher { .unencrypted }
        func setCipher(_ new: BcCipher) async {}

        func sendAndAwait(_ message: BcMessage, timeout: TimeInterval, stage: String) async throws -> BcMessage {
            if message.header.msgID == BcMessageID.motionRequest { await logins.subscribed() }
            let code: UInt16 = switch stage {
            case "legacy-upgrade": 0xDD00   // no encryption
            case "modern-login": await logins.login()
            default: 200
            }
            return BcMessage(
                header: BcHeader(
                    msgID: message.header.msgID, bodyLength: 0, channelID: 0, streamType: 0,
                    msgNum: 0, responseCode: code, msgClass: BcConstants.classModernWithOffset, payloadOffset: 0
                ),
                body: Data("<nonce>abc</nonce>".utf8)
            )
        }
    }
}
