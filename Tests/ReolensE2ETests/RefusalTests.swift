import Foundation
import ReolinkBaichuan
import Observation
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
    /// share `MockURLProtocol.server`.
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
            await camera.answer("Login", with: .login("short", lease: 1))
            _ = try await client.login()
            await client.logout()
            await expectRequests(["Login"])
        }

        // MARK: - A login that has to last

        /// The camera's lease, its age, and whether that is too little for what is needed.
        @Test("A login with too little time left is replaced by one that lasts", arguments: [
            (1800, 3600, 0, false), (1800, 3600, 1700, false), (1800, 3600, 1900, true),
            (1800, 600, 0, false), (1800, 600, 200, false), (1800, 600, 400, true),
            // A recording of an hour.
            (5400, 3600, 0, false), (5400, 3600, 500, false), (5400, 3600, 700, true),
        ] as [(TimeInterval, TimeInterval, TimeInterval, Bool)])
        func lastingLogin(needed: TimeInterval, lease: TimeInterval, age: TimeInterval, isReplaced: Bool) async throws {
            await client.setToken(Token(name: "old", issuedAt: Date(timeIntervalSinceNow: -age), leaseTime: lease))
            #expect(try await client.login(lasting: needed).name == (isReplaced ? "tok-1" : "old"))
            // The old one isn't logged out.
            await expectRequests(isReplaced ? ["Login"] : [])
            #expect(await client.currentToken?.name == (isReplaced ? "tok-1" : "old"))
        }

        @Test("Long recordings one after another don't fill the camera with logins")
        func lastingLoginsInARow() async throws {
            func age(_ minutes: TimeInterval) async {
                await client.setToken(Token(name: "old", issuedAt: Date(timeIntervalSinceNow: -minutes * 60), leaseTime: 3600))
            }
            await age(11)
            #expect(try await client.login(lasting: 5400).name == "tok-1")
            await age(11)
            #expect(try await client.login(lasting: 5400).name == "old")
            await age(31)
            #expect(try await client.login(lasting: 5400).name == "tok-2")
        }

        @Test("Without a new login, the one that still works has to do")
        func lastingLoginRefused() async throws {
            await client.setToken(Token(name: "old", issuedAt: Date(timeIntervalSinceNow: -3000), leaseTime: 3600))
            await camera.answer("Login", with: .refused("Login", -105, "too many logins"))
            // The player asks once for each quality.
            for _ in 0..<2 { #expect(try await client.login(lasting: 1800).name == "old") }
            #expect(await client.currentToken?.name == "old")
            await expectRequests(["Login"])
            clock.advance(by: .seconds(300))
            #expect(try await client.login(lasting: 1800).name == "tok-1")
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

        // MARK: - Five minutes later, then every hour

        @Test("A refused password rests for five minutes, then for an hour each time", arguments: [
            (Refusal(-504, "invalid password"), Refusal(-504, "invalid password")),
            // Any refusal starts the next hour, also one "login failed".
            (Refusal(-506, "account locked"), Refusal(-7, "login failed")),
        ])
        func rests(first: Refusal, then: Refusal) async {
            await camera.alwaysAnswer("Login", with: then.reply(to: "Login"))
            await camera.answer("Login", with: first.reply(to: "Login"))
            await tryLogins(3)
            for (logins, rest) in [(1, 300), (2, 3600), (3, 3600)] {
                clock.advance(by: .seconds(rest - 1))
                await tryLogins(3)
                await expectRequests(Array(repeating: "Login", count: logins))
                clock.advance(by: .seconds(1))
                await tryLogins(3)
                await expectRequests(Array(repeating: "Login", count: logins + 1))
            }
        }

        @Test("A login that works clears everything")
        func acceptedAgain() async throws {
            await camera.answer("Login", with: .refused("Login", -504, "invalid password"))
            await tryLogins(1)
            clock.advance(by: .seconds(300))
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
            let session = makeSession(transport: transport, baichuan: baichuan)
            // Leaves the coming back to the hub.
            session.sleep = { _ in throw CancellationError() }
            let hub = HubEngine(host: OneCamera(session: session), sweepInterval: .seconds(3600))
            func logins() async -> Int {
                if transport == .baichuan { await baichuan.count } else { await loginCount() }
            }

            // The hub asks every minute.
            for _ in 0..<2 { await hub.reconcile() }
            for (refused, rest) in [(1, 300), (2, 3600)] {
                #expect(await logins() == refused)
                clock.advance(by: .seconds(rest - 1))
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

        private func makeSession(
            transport: ControlTransport? = nil, baichuan: BaichuanLogins = BaichuanLogins(accepted: .max)
        ) -> CameraSession {
            var entry = CameraEntry(displayName: "Porch", host: credentials.host, port: 80, username: "admin")
            entry.controlTransport = transport
            let session = CameraSession(entry: entry, credentials: credentials, urlSession: urlSession, now: clock.now)
            session.makeBaichuanClient = baichuan.makeClient
            session.sleep = clock.sleep
            session.recordError = { _ in }
            return session
        }

        /// The camera drops the login and refuses the next one, which ends the session.
        private func endAtNextPoll(_ session: CameraSession) async {
            await camera.answer("GetMdState", with: .refused("GetMdState", -6, "please login first"))
            await camera.answer("Login", with: .refused("Login", -504, "invalid password"))
            await session.pollOnce()
            #expect(session.status == .error(ConnectFailureMessage.text(for: .authRejected)))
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
            for _ in 0..<3 { await session.connect() }
            await expectRequests(Array(repeating: "Login", count: logins))
            guard case .error(let message) = session.status else {
                Issue.record("expected an error, got \(session.status)")
                return
            }
            #expect(message.contains("Settings → Cameras"))
            await session.disconnect()
        }

        @Test("Try Again does try again")
        func tryAgain() async {
            await camera.alwaysAnswer("Login", with: .refused("Login", -504, "invalid password"))
            let session = makeSession()
            await session.connect()
            await session.reconnect()
            await expectRequests(["Login", "Login"])
            await session.disconnect()
        }

        @Test("A camera that refuses once while it starts up gets a second login")
        func startingUp() async {
            await camera.answer("Login", with: .refused("Login", -7, "login failed"))
            // Ends the connect here, before it opens the event connection.
            await camera.alwaysAnswer("GetDevInfo", with: .text("", status: 403))
            let session = makeSession()
            await session.connect()
            await expectRequests(["Login", "Login", "GetDevInfo tok-1"])
            await session.disconnect()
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
            await session.disconnect()
        }

        @Test("A login that ran out: one \"login failed\" during a poll doesn't end the session")
        func expiredLogin() async throws {
            await camera.answer("Login", with: .login("old", lease: 1), .refused("Login", -7, "login failed"))
            let session = makeSession()
            _ = try await session.client.login()
            session.channels = [ChannelStatus(channel: 0, name: "Porch", online: 1, typeInfo: nil, uid: nil, sleep: 0)]
            session.status = .connected
            await session.pollOnce()
            await expectRequests(["Login", "Login"])
            #expect(session.status == .connected)

            await session.pollOnce()
            await expectRequests(["Login", "Login", "Login", "GetMdState tok-1", "GetAiState tok-1"])
            await session.disconnect()
        }

        // MARK: - Coming back without a hub

        @Test("The waits: five minutes, then an hour, and five minutes again after a login that worked")
        func waits() async {
            let baichuan = BaichuanLogins(accepted: .max)
            let session = makeSession(baichuan: baichuan)
            await session.connect()
            await wait { await baichuan.subscriptions == 1 }
            await camera.answer("Login", with: .refused("Login", -504, "invalid password"))
            await endAtNextPoll(session)
            await wait { clock.waits == [.seconds(300)] }
            clock.advance(by: .seconds(300))
            await wait { clock.waits == [.seconds(300), .seconds(3600)] }
            #expect(await loginCount() == 3)

            clock.advance(by: .seconds(3600))
            await wait { await baichuan.subscriptions == 2 }
            #expect(session.status == .connected)
            // Time for a wait that nobody needs any more.
            for _ in 0..<1000 { await Task.yield() }
            #expect(clock.waits == [.seconds(300), .seconds(3600)])
            await endAtNextPoll(session)
            await wait { clock.waits == [.seconds(300), .seconds(3600), .seconds(300)] }
            await session.disconnect()
        }

        @Test("A refused Try Again comes back too", arguments: [true, false])
        func refusedTryAgain(newSession: Bool) async {
            await camera.alwaysAnswer("Login", with: .refused("Login", -504, "invalid password"))
            var session = makeSession()
            await session.connect()
            await wait { clock.waits == [.seconds(300)] }
            if newSession {
                // What the Mac does.
                await session.disconnect()
                session = makeSession()
                await session.connect()
            } else {
                await session.reconnect()
            }
            let rest = Duration.seconds(newSession ? 300 : 3600)
            await wait { clock.waits == [.seconds(300), rest] }
            #expect(await loginCount() == 2)

            await camera.alwaysAnswer("Login", with: nil)
            clock.advance(by: rest)
            await wait { session.status == .connected }
            #expect(await loginCount() == 3)
            await session.disconnect()
        }

        @Test("A try in between doesn't double the wait")
        func triesInBetween() async {
            await camera.alwaysAnswer("Login", with: .refused("Login", -504, "invalid password"))
            let session = makeSession()
            await session.connect()
            await wait { clock.waits == [.seconds(300)] }

            // Someone presses "Try Again" after three minutes.
            clock.advance(by: .seconds(180))
            await session.reconnect()
            await wait { clock.waits == [.seconds(300), .seconds(3600)] }

            // Ten minutes later a login goes past the session, which then waits for the rest only.
            clock.advance(by: .seconds(600))
            await session.client.forgetLoginRefusal()
            _ = try? await session.client.login()
            clock.advance(by: .seconds(3000))
            await wait { clock.waits == [.seconds(300), .seconds(3600), .seconds(600)] }
            #expect(await loginCount() == 3)

            await camera.alwaysAnswer("Login", with: nil)
            clock.advance(by: .seconds(600))
            await wait { session.status == .connected }
            #expect(await loginCount() == 4)
            await session.disconnect()
        }

        @Test("A camera that doesn't answer is asked again after five minutes")
        func unreachable() async {
            await camera.answer("Login", with: .refused("Login", -504, "invalid password"))
            await camera.alwaysAnswer("Login", with: .text("", status: 500))
            let session = makeSession()
            await session.connect()
            await wait { clock.waits == [.seconds(300)] }
            clock.advance(by: .seconds(300))
            await wait { clock.waits == [.seconds(300), .seconds(300)] }
            await camera.alwaysAnswer("Login", with: nil)
            clock.advance(by: .seconds(300))
            await wait { session.status == .connected }
            await session.disconnect()
        }

        @Test("A session that comes back keeps its new event connection when the old one ends")
        func oldEventsStillOpen() async {
            let baichuan = BaichuanLogins(accepted: .max)
            let session = makeSession(baichuan: baichuan)
            var clients: [BaichuanClient] = []
            session.makeBaichuanClient = {
                clients.append(baichuan.makeClient($0))
                return clients.last!
            }
            await session.connect()
            await wait { await baichuan.subscriptions == 1 }
            let oldEvents = session.baichuanTask

            await endAtNextPoll(session)
            await session.reconnect()
            await wait { await baichuan.subscriptions == 2 }
            // Already canceled, unless the test has failed above.
            oldEvents?.cancel()
            await oldEvents?.value
            #expect(clients.count == 2)
            // Talk, waking and alarm labels use this one.
            #expect(session.baichuanClient === clients.last)
            await session.disconnect()
        }

        @Test("A quick reconnect of the same session keeps polling")
        func keepsPolling() async {
            let session = makeSession()
            await session.connect()
            await endAtNextPoll(session)
            #expect(!session.pollManager.isRunning)
            await session.reconnect()
            // Time for the old polling to end.
            for _ in 0..<1000 { await Task.yield() }
            #expect(session.status == .connected)
            #expect(session.pollManager.isRunning)
            await session.disconnect()
        }

        @Test("Motion that polling sees and the event connection doesn't closes that connection")
        func missedEvents() async {
            let baichuan = BaichuanLogins(accepted: .max)
            let session = makeSession(baichuan: baichuan)
            await session.connect()
            await wait { await baichuan.subscriptions == 1 }
            let closes = await baichuan.closes
            await camera.setMotion(triggered: true)
            await session.pollOnce()
            #expect(await baichuan.closes == closes)
            clock.advance(by: .seconds(30))
            await session.pollOnce()
            #expect(await baichuan.closes == closes + 1)
            await session.disconnect()
        }

        @Test("Removing a camera ends its wait")
        func removedWhileWaiting() async {
            await camera.alwaysAnswer("Login", with: .refused("Login", -504, "invalid password"))
            let session = makeSession()
            await session.connect()
            let waiting = session.comeBackTask
            await session.disconnect()
            #expect(waiting?.isCancelled == true)
            #expect(session.comeBackTask == nil)
        }

        @Test("A refusal that arrives after the camera was removed starts no wait")
        func refusedAfterRemoval() async {
            await camera.alwaysAnswer("Login", with: .refused("Login", -504, "invalid password"))
            let session = makeSession()
            session.status = .connected
            // Removing a camera cancels its event connection, which runs this.
            let events = Task { await session.checkRefusedPassword() }
            events.cancel()
            _ = await events.value
            await expectRequests(["Login"])
            #expect(session.comeBackTask == nil)
            await session.disconnect()
        }

        @Test("the address for a clip's picture never costs a login, and there is none without the web API")
        func clipPictureAddress() async throws {
            let day = #"{"year":2026,"mon":12,"day":24,"hour":8,"min":0,"sec":0}"#
            let clip = try JSONDecoder().decode(SearchFile.self, from: Data(#"{"name":"a.mp4","StartTime":\#(day),"EndTime":\#(day)}"#.utf8))
            let login = Token(name: "open", issuedAt: Date(), leaseTime: 3600)

            let session = makeSession()
            #expect(await session.clipPictureURL(of: clip) == nil)
            await session.client.setToken(login)
            #expect(await session.clipPictureURL(of: clip) == session.streamURLs.recordingDownload(source: "a.mp4", token: "open"))

            let overBaichuan = makeSession(transport: .baichuan)
            await overBaichuan.connect()
            await overBaichuan.client.setToken(login)
            #expect(await overBaichuan.clipPictureURL(of: clip) == nil)
            await expectRequests([])
            await overBaichuan.disconnect()
        }

        @Test("the calendar's dots are the days of the month that was asked for, and a hub that stays busy gives none")
        func daysWithClips() async throws {
            await camera.answer("Search", with: .text(#"""
            [{"cmd":"Search","code":0,"value":{"SearchResult":{"channel":2,"Status":[
              {"year":2025,"mon":11,"table":"111111111111111111111111111111"},
              {"year":2025,"mon":12,"table":"0010000000000000000000010000000"}
            ]}}}]
            """#), .refused("Search", -17, "rcv failed"), .refused("Search", -17, "rcv failed"))
            let session = makeSession()
            let december = try #require(Calendar.gregorian.date(from: DateComponents(year: 2025, month: 12, day: 9)))
            #expect(await session.days(withClipsIn: december, channel: 2) == [3, 24])
            #expect(await session.days(withClipsIn: december, channel: 2).isEmpty)
            await expectRequests(["Login", "Search tok-1", "Search tok-1", "Search tok-1"])
            // Nothing was recorded yet, so the camera isn't asked.
            #expect(await session.days(withClipsIn: Date().addingTimeInterval(40 * 86_400), channel: 2).isEmpty)
            await expectRequests(["Login", "Search tok-1", "Search tok-1", "Search tok-1"])
        }

        @Test("the calendar asks a busy hub once more")
        func daysOnceBusy() async throws {
            await camera.answer("Search", with: .refused("Search", -17, "rcv failed"), .text(#"""
            [{"cmd":"Search","code":0,"value":{"SearchResult":{"channel":0,"Status":[
              {"year":2025,"mon":12,"table":"0010000000000000000000000000000"}
            ]}}}]
            """#))
            let december = try #require(Calendar.gregorian.date(from: DateComponents(year: 2025, month: 12, day: 9)))
            #expect(await makeSession().days(withClipsIn: december, channel: 0) == [3])
        }

        @Test("the Low clip of an opened clip is the one that overlaps it, also when the hub was busy at first")
        func lowClip() async throws {
            func time(_ minute: Int, _ second: Int) -> String {
                #"{"year":2025,"mon":12,"day":24,"hour":8,"min":\#(minute),"sec":\#(second)}"#
            }
            await camera.answer("Search", with: .refused("Search", -17, "rcv failed"), .text(#"""
            [{"cmd":"Search","code":0,"value":{"SearchResult":{"channel":0,"File":[
              {"name":"before","StartTime":\#(time(9, 0)),"EndTime":\#(time(10, 2))},
              {"name":"low","StartTime":\#(time(10, 2)),"EndTime":\#(time(10, 31))}
            ]}}}]
            """#), .refused("Search", -9, "not support"))
            let high = try JSONDecoder().decode(SearchFile.self, from: Data(
                #"{"name":"high","StartTime":\#(time(10, 0)),"EndTime":\#(time(10, 30))}"#.utf8
            ))
            let session = makeSession()
            var waits = 0
            #expect(await session.lowClip(for: high, channel: 0, waitWhileBusy: { waits += 1 })?.name == "low")
            #expect(waits == 1)
            #expect(await session.lowClip(for: high, channel: 0, waitWhileBusy: {}) == nil)
            #expect(session.searchLine.waitingCount == 0)
        }

        @Test("a search knows a camera that can't be reached from one that refuses", arguments: ["Login", "Search"])
        func unreachable(at command: String) async {
            await camera.alwaysAnswer(command, with: .closedPort)
            let session = makeSession(), day = Date()
            func search() async -> RecordingsSearchOutcome {
                await session.search(channel: 0, streamType: "main", start: day, end: day, captureRaw: false)
            }
            let gone = await search()
            guard case .unreachable = gone else {
                Issue.record("not known as unreachable")
                return
            }
            await camera.alwaysAnswer(command, with: .refused(command, -9, "not support"))
            let refused = await search()
            guard case .failure = refused else {
                Issue.record("a refusal isn't a failed connection")
                return
            }
        }

        @Test("a camera's searches wait in one line, and the one for an opened clip goes first")
        func searchesInLine() async throws {
            await camera.alwaysAnswer("Search", with: .text(
                #"[{"cmd":"Search","code":0,"value":{"SearchResult":{"channel":0,"Status":[],"File":[]}}}]"#
            ))
            let session = makeSession(), day = try #require(Calendar.gregorian.date(from: DateComponents(year: 2025, month: 12, day: 9)))
            let clip = SearchFile(name: "high", StartTime: ReolinkTime(date: day), EndTime: ReolinkTime(date: day.addingTimeInterval(30)))
            var finished: [String] = []
            let gate = AsyncStream.makeStream(of: Void.self)
            // It has its turn when this line is done.
            let running = Task.immediate { try await session.searchLine.run { for await _ in gate.stream {} } }
            /// Stands in line before this returns.
            func start(_ name: String, _ search: @escaping @MainActor () async -> Void) async -> Task<Void, Never> {
                let before = session.searchLine.waitingCount
                let task = Task {
                    await search()
                    finished.append(name)
                }
                while session.searchLine.waitingCount == before { await Task.yield() }
                return task
            }
            let tasks = [
                await start("list") { _ = await session.search(channel: 0, streamType: "main", start: day, end: day, captureRaw: false) },
                await start("days") { _ = await session.days(withClipsIn: day, channel: 0) },
                await start("opened") { _ = await session.lowClip(for: clip, channel: 0) },
            ]
            await expectRequests([])
            gate.continuation.finish()
            try await running.value
            for task in tasks { await task.value }
            #expect(finished == ["opened", "list", "days"])
        }

        @Test("a camera whose web API is back can be searched once it has connected")
        func webAPIIsBack() {
            let session = makeSession(transport: .baichuan)
            #expect(session.hasNoWebAPI)
            session.status = .connected
            #expect(!session.hasNoWebAPI)
        }

        @Test("a device waits for its first try only once, also when that was refused, and not after a disconnect")
        func waitsForFirstTry() async {
            await camera.alwaysAnswer("Login", with: .refused("Login", -504, "invalid password"))
            let session = makeSession()
            #expect(session.status == .disconnected)
            #expect(session.expectedStatus == .connecting)
            await session.connect()
            #expect(session.expectedStatus == session.status)
            await session.disconnect()
            #expect(session.status == .disconnected)
            #expect(session.expectedStatus == .disconnected)
        }

        // MARK: - A refused password, over Baichuan

        @Test("Baichuan: a refused password ends the connect, with no login over the web API, and comes back")
        func baichuanRefuses() async {
            let baichuan = BaichuanLogins(accepted: 0)
            let session = makeSession(transport: .baichuan, baichuan: baichuan)
            for tries in 1...3 {
                await session.connect()
                await wait { clock.waits == Array(repeating: .seconds(300), count: tries) }
            }
            #expect(await baichuan.count == 1)
            #expect(session.status == .error(ConnectFailureMessage.text(for: .authRejected)))

            await baichuan.acceptFromNowOn()
            clock.advance(by: .seconds(300))
            await wait { session.status == .connected }
            await expectRequests([])
            await session.disconnect()
        }

        @Test("Baichuan: the event connection stops at the second refusal, and comes back")
        func baichuanEvents() async {
            let baichuan = BaichuanLogins(accepted: 1)
            let session = makeSession(transport: .baichuan, baichuan: baichuan)
            // So it was the last time.
            #expect(session.hasNoWebAPI)
            await session.connect()
            #expect(session.usingBaichuanControl)
            #expect(session.hasNoWebAPI)
            await wait { clock.waits == [.seconds(300)] }
            #expect(await baichuan.count == 3)
            #expect(session.status == .error(ConnectFailureMessage.text(for: .authRejected)))

            // The camera takes the password again: once to connect, once for events.
            await baichuan.acceptFromNowOn()
            clock.advance(by: .seconds(300))
            await wait { await baichuan.subscriptions == 1 }
            #expect(await baichuan.count == 5)
            #expect(session.status == .connected)
            await expectRequests([])
            await session.disconnect()
        }

        @Test("Baichuan refused twice: only a login over the web API keeps the session", arguments: [
            (nil, ConnectionStatus.connected),
            (Reply.refused("Login", -7, "login failed"), .error(ConnectFailureMessage.text(for: .authRejected))),
            (Reply.refused("Login", -504, "invalid password"), .error(ConnectFailureMessage.text(for: .authRejected))),
            (Reply.refused("Login", -506, "account locked"), .error(ConnectFailureMessage.text(for: .accountLocked))),
            // These don't say, so Baichuan's word counts.
            (Reply.text("", status: 500), .error(ConnectFailureMessage.text(for: .authRejected))),
            (Reply.closedPort, .error(ConnectFailureMessage.text(for: .authRejected))),
        ])
        func webAPISettles(reply: Reply?, status: ConnectionStatus) async {
            if let reply { await camera.alwaysAnswer("Login", with: reply) }
            let session = makeSession()
            session.status = .connected
            _ = await session.checkRefusedPassword()
            await expectRequests(["Login"])
            #expect(session.status == status)
            // One refusal, and not one for each connection.
            if reply != nil { await wait { clock.waits == [.seconds(300)] } }
            await session.disconnect()
        }

        @Test("Baichuan refuses for a day while the web API doesn't say", arguments: [
            // The web API answers, so nothing asks Baichuan again.
            (Reply.text("", status: 500), 2),
            // Two at once, two with five minutes between them, then one an hour.
            (Reply.closedPort, 27),
        ])
        func unclearForADay(reply: Reply, logins: Int) async {
            await camera.answer("Login", with: .login("tok-0"))
            await camera.alwaysAnswer("Login", with: reply)
            let baichuan = BaichuanLogins(accepted: 0)
            let session = makeSession(baichuan: baichuan)
            session.sleep = clock.skip
            await session.connect()
            await wait { clock.dayIsOver }
            let count = await baichuan.count
            #expect(count == logins, "waited \(clock.waits.map { $0.components.seconds })")
            await session.disconnect()
        }

        @Test("Removing a camera during its Baichuan login leaves nothing connected", arguments: [Int.max, 0])
        func removedDuringLogin(accepted: Int) async {
            let baichuan = BaichuanLogins(accepted: accepted, answers: false)
            let session = makeSession(transport: .baichuan, baichuan: baichuan)
            let connecting = Task { await session.connect() }
            await wait { await baichuan.count == 1 }
            await session.disconnect()
            await baichuan.answer()
            await connecting.value
            #expect(session.status == .disconnected)
            #expect(session.baichuanTask == nil)
            #expect(session.comeBackTask == nil)
            await session.disconnect()
        }

        @Test("Removing a camera just as its web login is done leaves nothing connected")
        func removedAsItConnects() async {
            let session = makeSession()
            var removing: Task<Void, Never>?
            // The channels are the last thing a connect loads.
            withObservationTracking { _ = session.channels } onChange: {
                MainActor.assumeIsolated {
                    removing = Task.immediate { await session.disconnect() }
                }
            }
            await session.connect()
            await removing?.value
            #expect(removing != nil)
            #expect(session.status == .disconnected)
            #expect(session.baichuanTask == nil)
            await session.disconnect()
        }

        @Test("A channel number no camera can have is left out")
        func impossibleChannels() async {
            await camera.alwaysAnswer("GetChannelstatus", with: .text(
                #"[{"cmd":"GetChannelstatus","code":0,"value":{"count":4,"status":[{"channel":0,"online":1},{"channel":255,"online":1},{"channel":256,"online":1},{"channel":-1,"online":1}]}}]"#))
            let session = makeSession()
            await session.connect()
            #expect(session.channels.map(\.channel) == [0, 255])
            await session.disconnect()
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
            let directory = FileManager.default.temporaryDirectory.appending(path: "reolens-previews-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: directory) }
            let service = CameraPreviewService(urlSession: urlSession, directory: directory)
            let id = UUID()
            let session = makeSession()
            _ = try await session.client.login()
            let url = try #require(await session.snapshotURL(channel: 0))

            #expect(await service.refresh(snapshotURL: url, cameraID: id, channel: 0, turn: 0) == MockReolinkServer.jpeg)
            await camera.alwaysAnswer("Snap", with: .refused("Snap", -6, "please login first"))
            #expect(await service.refresh(snapshotURL: url, cameraID: id, channel: 0, turn: 0) == nil)
            #expect(service.cachedData(cameraID: id, channel: 0) == MockReolinkServer.jpeg)
            await service.purge(cameraID: id)
            // A preview is background work, so it doesn't log in.
            await expectRequests(["Login", "Snap tok-1", "Snap tok-1"])
        }

        // MARK: - Helpers

        /// Ends with the time limit too, so that a session that never comes back fails the test.
        private func wait(
            sourceLocation: SourceLocation = #_sourceLocation, until isTrue: () async -> Bool
        ) async {
            while await !isTrue(), !Task.isCancelled { await Task.yield() }
            #expect(await isTrue(), sourceLocation: sourceLocation)
        }

        private func loginCount() async -> Int {
            await camera.requests.count { $0 == "Login" }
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

/// Moves only when the test says so, so no test really waits.
private final class TestClock: Sendable {
    private static let start = ContinuousClock.now
    private let time = Mutex(start)
    private let longWaits = Mutex([Duration]())

    /// The waits of a minute or more that a session asked for.
    var waits: [Duration] { longWaits.withLock { $0 } }
    var dayIsOver: Bool { now() - Self.start >= .seconds(86_400) }

    @Sendable func now() -> ContinuousClock.Instant { time.withLock { $0 } }
    func advance(by duration: Duration) { time.withLock { $0 += duration } }

    /// A short wait is over at once, a long one when the clock gets there.
    @Sendable func sleep(for duration: Duration) async throws {
        try Task.checkCancellation()
        guard duration >= .seconds(60) else { return }
        let end = now() + duration
        longWaits.withLock { $0.append(duration) }
        while now() < end {
            await Task.yield()
            try Task.checkCancellation()
        }
    }

    /// Moves the clock by itself, until a day is over.
    @Sendable func skip(_ duration: Duration) async throws {
        try Task.checkCancellation()
        if duration >= .seconds(60) { longWaits.withLock { $0.append(duration) } }
        advance(by: duration)
        while dayIsOver {
            await Task.yield()
            try Task.checkCancellation()
        }
    }
}

@MainActor
private final class OneCamera: HubCameraHosting {
    private let session: CameraSession

    init(session: CameraSession) { self.session = session }

    var hostableCameraList: [HubCameraDescriptor] { [.init(id: session.entry.id, displayName: "Porch")] }
    var listIsUnreadable: Bool { false }
    func reloadFromStorageIfChanged() {}
    func hasCredentials(for id: UUID) -> Bool { true }
    func connectionStatus(for id: UUID) -> ConnectionStatus? { session.status }
    func connectCamera(_ id: UUID) async { await session.connect() }
    func disconnectCamera(_ id: UUID) async { await session.disconnect() }
}

/// A camera's Baichuan side: accepts the first logins, then refuses the password.
actor BaichuanLogins {
    private var accepted: Int
    private var answers: Bool
    private let refusal: UInt16
    private(set) var count = 0
    private(set) var subscriptions = 0
    private(set) var closes = 0
    private var streams: [AsyncStream<BcMessage>.Continuation] = []

    init(accepted: Int, answers: Bool = true, refusal: UInt16 = 401) {
        self.refusal = refusal
        self.accepted = accepted
        self.answers = answers
    }

    func acceptFromNowOn() { accepted = .max }
    func answer() { answers = true }
    private func subscribed() { subscriptions += 1 }
    private func closed() { closes += 1 }

    /// Stays open, as on a camera.
    private func open() -> AsyncStream<BcMessage> {
        let (stream, continuation) = AsyncStream<BcMessage>.makeStream()
        streams.append(continuation)
        return stream
    }

    nonisolated func makeClient(_ credentials: BaichuanCredentials) -> BaichuanClient {
        BaichuanClient(credentials: credentials, transport: Connection(logins: self))
    }

    private func login() async -> UInt16 {
        count += 1
        let isAccepted = count <= accepted
        while !answers { await Task.yield() }
        return isAccepted ? 200 : refusal
    }

    private struct Connection: BcMessageTransport {
        let logins: BaichuanLogins

        func connect() async throws {}
        func close() async { await logins.closed() }
        func subscribe() async -> AsyncStream<BcMessage> { await logins.open() }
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
