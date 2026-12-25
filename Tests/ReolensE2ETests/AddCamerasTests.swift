import Foundation
import ReolinkBaichuan
import Testing
@testable import AppShared
@testable import ReolinkAPI

extension EndToEndTests {
    /// Adding cameras: sign in first, save what works. Every camera is a mock, and
    /// the list, the passwords and the settings are in memory or a throwaway file.
    @Suite("Adding cameras", .timeLimit(.minutes(1)))
    @MainActor
    struct AddingCameras {
        private final class List: CameraListPersistence.Backend {
            var data: Data?
            var refusesWrites = false
            /// Another device's list, which comes in just before the next write.
            var arriving: Data?
            func read() -> Data? { data }
            func write(_ data: Data) throws {
                if refusesWrites { throw CocoaError(.fileWriteOutOfSpace) }
                self.data = data
            }
            func conflict() -> CameraListPersistence.Conflict? { nil }
            func inOneStep(_ body: () throws -> Void) throws {
                if let arriving { (data, self.arriving) = (arriving, nil) }
                try body()
            }
        }

        private final class Passwords: KeychainItems {
            var stored: [String: String] = [:]
            func read(account: String, synced: Bool) -> String? { synced ? nil : stored[account] }
            func write(_ password: String, account: String, synced: Bool) -> Bool {
                stored[account] = password
                return true
            }
            func delete(account: String, synced: Bool) { if !synced { stored[account] = nil } }
            func modified(account: String, synced: Bool) -> Date? { nil }
            func exists(account: String, synced: Bool) -> Bool? { !synced && stored[account] != nil }
        }

        /// Removes its file, which is in the temporary folder, when the test ends.
        private final class Settings {
            private let name = FileManager.default.temporaryDirectory.appending(path: "adding-\(UUID().uuidString)").path
            let defaults: UserDefaults
            init() { defaults = UserDefaults(suiteName: name)! }
            deinit {
                UserDefaults.standard.removePersistentDomain(forName: name)
                try? FileManager.default.removeItem(atPath: name + ".plist")
            }
        }

        /// Port 9000 of a camera that is switched off.
        private struct Nothing: BcMessageTransport {
            func connect() async throws { throw URLError(.cannotConnectToHost) }
            func close() async {}
            func subscribe() async -> AsyncStream<BcMessage> { AsyncStream { $0.finish() } }
            func nextMessageNumber() async -> UInt16 { 0 }
            func currentCipher() async -> BcCipher { .unencrypted }
            func setCipher(_ new: BcCipher) async {}
            func sendAndAwait(_ message: BcMessage, timeout: TimeInterval, stage: String) async throws -> BcMessage {
                throw URLError(.cannotConnectToHost)
            }
        }

        private let list = List()
        private let passwords = Passwords()
        private let settings = Settings()
        private let preferences: AppPreferences
        private let store: CameraStore
        private let model = AddCameras()
        private let porch = MockReolinkServer(), yard = MockReolinkServer(), gate = MockReolinkServer()

        private static let porchHost = "192.0.2.41", yardHost = "192.0.2.42", gateHost = "192.0.2.43"

        init() {
            MockURLProtocol.server = nil
            MockURLProtocol.serversByHost = [Self.porchHost: porch, Self.yardHost: yard, Self.gateHost: gate]
            preferences = AppPreferences(defaults: settings.defaults)
            store = CameraStore(
                listPersistence: CameraListPersistence(backend: list, errors: AppErrorRecorder(storeURL: nil)),
                preferences: preferences,
                keychainStore: CameraKeychainStore(items: passwords)
            )
            store.purgePreviews = { _ in }
            use(nil)
        }

        /// How port 9000 answers.
        private func use(_ baichuan: BaichuanLogins?) {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [MockURLProtocol.self]
            let urlSession = URLSession(configuration: config)
            model.check.makeSession = { entry, credentials, policy in
                // In place of the handshake, which the mock doesn't have.
                policy.onObserved("first")
                policy.onObserved("second")
                let session = CameraSession(entry: entry, credentials: credentials, tlsPolicy: policy, urlSession: urlSession)
                session.recordError = { _ in }
                session.makeBaichuanClient = {
                    baichuan?.makeClient($0) ?? BaichuanClient(credentials: $0, transport: Nothing())
                }
                return session
            }
        }

        /// Finds the three cameras and chooses them.
        private func choose(_ devices: DiscoveredDevice...) async {
            model.findCameras = { _, report in
                report(CameraScan.Progress(devices: devices, tried: 1))
                return .granted
            }
            await model.scan(preferences)
            for device in devices { model.toggle(device.host) }
        }

        private func found(_ host: String, _ name: String? = nil, _ transport: ControlTransport? = .http) -> DiscoveredDevice {
            DiscoveredDevice(host: host, port: 80, name: name, kindHint: "Camera", controlTransport: transport)
        }

        private func typed(_ host: String = "", name: String = "") -> CameraEntryDraft {
            CameraEntryDraft(displayName: name, host: host, port: "80", username: "admin")
        }

        private func add(_ draft: CameraEntryDraft? = nil) async -> AddCameras.Outcome? {
            var draft = draft ?? typed()
            return await model.add(typed: &draft, password: "hunter2", to: store)
        }

        @Test("an address of one's own leaves no found camera chosen")
        func chooseNone() async {
            await choose(found(Self.porchHost), found(Self.yardHost))
            #expect(model.targets(typed: typed(), in: []).count == 2)
            model.chooseNone()
            #expect(model.targets(typed: typed(Self.gateHost), in: []) == [.typed])
        }

        @Test("no advice about a saved camera while one is added")
        func details() {
            #expect(ConnectFailureMessage.Reason.authRejected.details == nil)
            #expect(ConnectFailureMessage.Reason.tls.details == nil)
            #expect(ConnectFailureMessage.Reason.cameraError(-5).details?.contains("-5") == true)
            #expect(ConnectFailureMessage.Reason.refusedPort.details != nil)
        }

        private func wait(until isTrue: () async -> Bool) async {
            while await !isTrue(), !Task.isCancelled { await Task.yield() }
            #expect(await isTrue())
        }

        @Test("three cameras, one with another password: two are saved, one stays")
        func oneWrongPassword() async throws {
            await yard.alwaysAnswer("Login", with: .refused("Login", -504, "invalid password"))
            await choose(found(Self.porchHost, "Porch"), found(Self.yardHost, "Yard"), found(Self.gateHost, "Gate"))
            #expect(await add() == .someLeft)
            #expect(Set(store.cameras.map(\.displayName)) == ["Porch", "Gate"])
            #expect(passwords.stored.values.sorted() == ["hunter2", "hunter2"])
            #expect(model.chosen == [Self.yardHost])
            #expect(model.attempts == [.found(Self.yardHost): .failed(.authRejected)])
            // The password is wrong, so there is nothing to save.
            #expect(model.unreachable(typed: typed(), in: store.cameras).isEmpty)
            // The first in the list, not the slowest.
            #expect(store.selection?.deviceID == store.cameras.first { $0.displayName == "Porch" }?.id)

            await yard.alwaysAnswer("Login", with: nil)
            #expect(await add() == .allAdded)
            #expect(store.cameras.count == 3 && model.added.count == 3 && model.attempts.isEmpty)
            // Those that were saved aren't asked again.
            #expect(await porch.requests.count { $0 == "Login" } == 1)
        }

        @Test("each press signs in once, whatever the camera says", arguments: [(-7, "login failed"), (-504, "invalid password")])
        func onePress(code: Int, detail: String) async {
            await porch.alwaysAnswer("Login", with: .refused("Login", code, detail))
            await choose(found(Self.porchHost))
            #expect(await add() == .someLeft)
            #expect(model.attempts == [.found(Self.porchHost): .failed(.authRejected)])
            #expect(await porch.requests == ["Login"])
            #expect(store.cameras.isEmpty && passwords.stored.isEmpty)
        }

        @Test("a camera that is switched off is only saved with Add Anyway")
        func unreachable() async {
            await porch.alwaysAnswer("Login", with: .closedPort)
            await choose(found(Self.porchHost, "Porch"))
            #expect(await add() == .someLeft)
            #expect(store.cameras.isEmpty)
            #expect(model.unreachable(typed: typed(), in: store.cameras) == [.found(Self.porchHost)])

            var draft = typed()
            #expect(model.addAnyway(typed: &draft, password: "hunter2", to: store) == .allAdded)
            #expect(store.cameras.map(\.displayName) == ["Porch"])
            #expect(passwords.stored.count == 1)
        }

        @Test("what the sign-in finds out is saved: HTTPS, its port and the first certificate")
        func learnsHTTPS() async throws {
            // Nothing on port 80. The next request is the one to 443.
            await porch.answer("Login", with: .closedPort)
            await choose(found(Self.porchHost, nil, nil))
            #expect(await add() == .allAdded)
            let camera = try #require(store.cameras.first)
            #expect(camera.port == 443 && camera.useHTTPS && camera.controlTransport == .https)
            #expect(camera.tlsFingerprint == "first")
        }

        @Test("a camera with only port 9000 is saved as one")
        func learnsBaichuan() async throws {
            await porch.alwaysAnswer("Login", with: .closedPort)
            let baichuan = BaichuanLogins(accepted: .max)
            use(baichuan)
            await choose(found(Self.porchHost, "Porch"))
            #expect(await add() == .allAdded)
            let camera = try #require(store.cameras.first)
            #expect(camera.port == 80 && !camera.useHTTPS && camera.controlTransport == .baichuan)
            #expect(camera.tlsFingerprint == nil)
            // Signs in once and doesn't listen for events.
            #expect(await baichuan.count == 1)
            #expect(await baichuan.subscriptions == 0)
        }

        @Test("a camera that answers strangely on port 9000 gets one sign-in there, not two")
        func oneBaichuanLogin() async {
            await porch.alwaysAnswer("Login", with: .closedPort)
            let baichuan = BaichuanLogins(accepted: 0, refusal: 400)
            use(baichuan)
            await choose(found(Self.porchHost, "Porch", .baichuan))
            #expect(await add() == .someLeft)
            #expect(await baichuan.count == 1)
            #expect(store.cameras.isEmpty)
            #expect(model.attempts == [.found(Self.porchHost): .failed(.unreadable)])
        }

        @Test("only a camera that doesn't answer can be saved without signing in", arguments: [
            (.refusedPort, true), (.timedOut, true), (.hostNotFound, true), (.offline, true),
            (.localNetworkDenied, true), (.generic, true), (.authRejected, false), (.accountLocked, false),
            (.tooManyLogins, false), (.tls, false), (.cameraError(-1), false), (.httpError(404), false), (.unreadable, false),
        ] as [(ConnectFailureMessage.Reason, Bool)])
        func addAnyway(reason: ConnectFailureMessage.Reason, isOffered: Bool) {
            #expect(reason.isUnreachable == isOffered)
        }

        @Test("a scan that ends during the sign-in, without the camera, doesn't hide that it failed")
        func scanEndsDuringSignIn() async {
            let baichuan = BaichuanLogins(accepted: 0, answers: false)
            use(baichuan)
            await choose(found(Self.porchHost, "Porch", .baichuan))
            let adding = Task { await add() }
            await wait { await baichuan.count == 1 }
            model.findCameras = { _, _ in .granted }
            await model.scan(preferences)
            await baichuan.answer()
            #expect(await adding.value == .someLeft)
            #expect(model.scan.devices.map(\.host) == [Self.porchHost])
            #expect(model.attempts == [.found(Self.porchHost): .failed(.authRejected)])
        }

        @Test("nothing goes on after the sign-in")
        func leavesNothing() async {
            var sessions: [CameraSession] = []
            let make = model.check.makeSession
            model.check.makeSession = {
                let session = make($0, $1, $2)
                sessions.append(session)
                return session
            }
            await yard.alwaysAnswer("Login", with: .refused("Login", -504, "invalid password"))
            await choose(found(Self.porchHost), found(Self.yardHost))
            _ = await add()
            #expect(sessions.count == 2)
            for session in sessions {
                #expect(session.status == .disconnected)
                #expect(session.baichuanTask == nil && session.comeBackTask == nil)
                #expect(await session.client.currentToken == nil)
            }
        }

        @Test("the typed name wins, then the one from the scan, then the camera's own")
        func names() async {
            await choose(found(Self.porchHost, "Porch"), found(Self.yardHost))
            #expect(await add(typed(Self.gateHost, name: "My Gate")) == .allAdded)
            func name(_ host: String) -> String? { store.cameras.first { $0.host == host }?.displayName }
            #expect(name(Self.porchHost) == "Porch")
            #expect(name(Self.yardHost) == "Hub")
            #expect(name(Self.gateHost) == "My Gate")
        }

        @Test("a typed name also counts for the only chosen camera")
        func nameForChosen() async {
            await choose(found(Self.porchHost, "Porch"))
            #expect(await add(typed(name: "Mine")) == .allAdded)
            #expect(store.cameras.map(\.displayName) == ["Mine"])
        }

        @Test("a name typed before a second camera was chosen goes to neither")
        func nameForSeveral() async {
            await yard.alwaysAnswer("Login", with: .refused("Login", -504, "invalid password"))
            await choose(found(Self.porchHost, "Porch"), found(Self.yardHost, "Yard"))
            var draft = typed(name: "Mine")
            #expect(await model.add(typed: &draft, password: "hunter2", to: store) == .someLeft)
            await yard.alwaysAnswer("Login", with: nil)
            #expect(await model.add(typed: &draft, password: "hunter2", to: store) == .allAdded)
            #expect(store.cameras.map(\.displayName) == ["Porch", "Yard"])
        }

        @Test("typing a camera that turns out to be in the list says so")
        func typedIsThere() async {
            #expect(store.add(CameraEntry(displayName: "Mine", host: Self.porchHost, port: 443, username: "admin", useHTTPS: true), password: "x"))
            await porch.answer("Login", with: .closedPort)
            #expect(await add(typed(Self.porchHost)) == .invalid([.host: CameraEntryDraft.alreadyAdded]))
            #expect(store.cameras.count == 1 && Array(passwords.stored.values) == ["x"])
        }

        @Test("a typed address of a chosen camera counts once")
        func typedAndChosen() async {
            await choose(found(Self.porchHost, "Porch"))
            #expect(model.targets(typed: typed(Self.porchHost), in: []) == [.typed])
            #expect(await add(typed(Self.porchHost, name: "Mine")) == .allAdded)
            #expect(store.cameras.map(\.displayName) == ["Mine"])
        }

        @Test("a mistake in the typed fields starts nothing")
        func invalid() async {
            await choose(found(Self.porchHost, "Porch"))
            guard case .invalid(let errors)? = await add(typed("http://192.0.2.43")) else {
                Issue.record("expected an error")
                return
            }
            #expect(errors[.host] != nil)
            #expect(await porch.requests.isEmpty)
            #expect(store.cameras.isEmpty && !model.isSigningIn)
        }

        @Test("a camera that is in the list already can't be added again")
        func alreadyAdded() async {
            #expect(store.add(CameraEntry(displayName: "Mine", host: Self.porchHost, port: 8000, username: "viewer"), password: "x"))
            await choose(found(Self.porchHost, "Porch"))
            #expect(AddCameras.saved(Self.porchHost, in: store.cameras)?.displayName == "Mine")
            #expect(model.targets(typed: typed(), in: store.cameras).isEmpty)
        }

        @Test("closing the form in the middle saves nothing more")
        func closed() async {
            let baichuan = BaichuanLogins(accepted: .max, answers: false)
            use(baichuan)
            await choose(found(Self.porchHost, "Porch", .baichuan))
            let adding = Task { await add() }
            await wait { await baichuan.count == 1 }
            #expect(model.isSigningIn)
            adding.cancel()
            await baichuan.answer()
            #expect(await adding.value == nil)
            #expect(store.cameras.isEmpty && passwords.stored.isEmpty && !model.isSigningIn)
        }

        /// What another device saved, without its password.
        private func listOfAnotherDevice(_ camera: CameraEntry) throws -> Data {
            let list = List()
            let other = CameraStore(
                listPersistence: CameraListPersistence(backend: list, errors: AppErrorRecorder(storeURL: nil)),
                preferences: preferences,
                keychainStore: CameraKeychainStore(items: Passwords())
            )
            #expect(other.add(camera, password: "x"))
            return try #require(list.data)
        }

        @Test("a camera that another device adds during the sign-in is there once, with this password", arguments: [
            (true, 80), (true, 8000), (false, 80),
        ])
        func addedElsewhere(beforeSaving: Bool, port: Int) async throws {
            let theirs = CameraEntry(displayName: "Theirs", host: Self.porchHost, port: port, username: "admin")
            let data = try listOfAnotherDevice(theirs)
            let baichuan = BaichuanLogins(accepted: .max, answers: false)
            use(baichuan)
            await choose(found(Self.porchHost, "Porch", .baichuan))
            let adding = Task { await add() }
            await wait { await baichuan.count == 1 }
            if beforeSaving {
                list.data = data
                store.reloadFromStorageIfChanged()
                #expect(store.cameras.map(\.id) == [theirs.id])
            } else {
                list.arriving = data
            }
            await baichuan.answer()
            #expect(await adding.value == .allAdded)
            #expect(store.cameras.map(\.id) == [theirs.id])
            #expect(model.added == [theirs.id])
            #expect(store.selection?.deviceID == theirs.id)
            #expect(passwords.stored.count == 1)
            #expect(CameraKeychainStore(items: passwords).password(for: theirs.id) == "hunter2")
        }

        @Test("a list that can't be saved keeps the camera chosen")
        func listNotSaved() async {
            list.refusesWrites = true
            await choose(found(Self.porchHost, "Porch"))
            #expect(await add() == .someLeft)
            #expect(model.saveFailed && store.cameras.isEmpty && model.chosen == [Self.porchHost])
        }

        @Test("only the first scan on a device waits, and a refused permission doesn't count")
        func firstScan() async {
            var first: [Bool] = []
            for permission in [LocalNetworkPermission.State.denied, .pending, .granted, .granted] {
                model.findCameras = { isFirst, _ in
                    first.append(isFirst)
                    return permission
                }
                await model.scan(preferences)
                #expect(model.isDenied == (permission == .denied))
            }
            #expect(first == [true, true, true, false])
            #expect(AppPreferences(defaults: settings.defaults).hasScannedNetwork)
        }
    }
}
