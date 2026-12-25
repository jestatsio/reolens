import Foundation
import Testing
@testable import AppShared

@MainActor
@Suite("What the main window shows")
struct AppHomeTests {
    private let items = FakeItems(), defaults = MemoryDefaults(), list = MemoryCameraList()
    private let camera = CameraEntry(displayName: "Porch", host: "192.0.2.1", username: "admin")
    /// A launch of the app. Everything it saved before is still there.
    private func launch(footage: URL? = nil) -> AppHome {
        let places = HomePlaces(
            keychain: CameraKeychainStore(items: items, defaults: defaults), hubExpansion: HubExpansionStore(kv: nil, defaults: defaults),
            searches: NLSearchHistory(defaults: defaults), alerts: NotificationHistory(storeURL: nil),
            recordings: RecordingIndex(storeURL: nil), recordingLists: RecordingsCache(), sample: nil)
        let store = CameraStore(
            listPersistence: CameraListPersistence(backend: list, errors: AppErrorRecorder(storeURL: nil)),
            preferences: AppPreferences(defaults: defaults), places: places)
        store.purgePreviews = { _ in }  // the real one creates a folder in the user's caches
        let home = AppHome(store: store, footage: footage, defaults: defaults)
        home.refresh()
        return home
    }
    private func listHasCamera(password: Bool) throws {
        list.write(try JSONEncoder().encode([camera]))
        if password { items.local[camera.id.uuidString] = "secret" }
    }
    @Test("a new user gets the wizard, and never What's New")
    func newUser() {
        let home = launch()
        #expect(home.screen == .setup)
        home.begin(home.facts())
        #expect(home.setupPath == [.find])
        _ = home.store.add(camera, password: "secret")
        home.goOn(from: .live(camera.id), home.facts())
        #expect(home.setupPath.last == .alerts)
        home.finishSetup()
        #expect(home.screen == .app)
        #expect(launch().screen == .app)
    }
    @Test("somebody updating with a working camera gets What's New once, and never the wizard")
    func updating() throws {
        try listHasCamera(password: true)
        let home = launch()
        #expect(home.screen == .whatsNew)
        home.closeWhatsNew()
        #expect(launch().screen == .app)
        home.store.remove(camera.id)
        home.refresh()
        #expect(home.screen == .app)    // nothing pops up later in the same launch
    }
    @Test("a skipped wizard doesn't come back by itself")
    func skipped() {
        launch().finishSetup()
        let home = launch()
        #expect(home.screen == .app)
        home.runSetupAgain()
        #expect(home.screen == .setup)
        home.begin(home.facts())
        #expect(launch().screen == .app)
    }
    @Test("after an update, setup that was run again doesn't come back by itself")
    func runAgainAfterAnUpdate() throws {
        try listHasCamera(password: true)
        let home = launch()
        #expect(home.screen == .whatsNew)
        home.closeWhatsNew()
        home.runSetupAgain()
        home.begin(home.facts())
        #expect(launch().screen == .app)
    }
    @Test("closing the app in the middle isn't skipping")
    func closedInTheMiddle() {
        let home = launch()
        home.begin(home.facts())
        _ = home.store.add(camera, password: "secret")
        let next = launch()
        #expect(next.screen == .setup)
        next.begin(next.facts())
        #expect(next.setupPath == [.alerts])
    }
    @Test("a second device asks only for passwords")
    func secondDevice() throws {
        try listHasCamera(password: false)
        let home = launch()
        #expect(home.screen == .setup)
        home.begin(home.facts())
        #expect(home.setupPath == [.passwords])
    }
    @Test("Back from a new camera's video, Set Up shows that video again")
    func backFromVideo() {
        let home = launch()
        home.begin(home.facts())
        _ = home.store.add(camera, password: "secret")
        home.added(camera.id)
        #expect(home.setupPath == [.live(camera.id)])
        home.setupPath = []
        home.begin(home.facts())
        #expect(home.setupPath == [.live(camera.id)])
        home.setupPath = []
        home.store.remove(camera.id)
        home.begin(home.facts())
        #expect(home.setupPath == [.find])
    }
    @Test("a password that arrives while Welcome waits closes it, but not once somebody began")
    func arrivesLate() throws {
        let waiting = launch(), begun = launch()
        try listHasCamera(password: true)
        waiting.store.reloadFromStorageIfChanged()
        waiting.refresh()
        #expect(waiting.screen == .app)
        #expect(launch().screen == .app)
        begun.begin(begun.facts())
        begun.store.reloadFromStorageIfChanged()
        begun.refresh()
        #expect(begun.screen == .setup)
    }
    @Test("a locked Keychain or an unreadable list shows neither, and is asked again")
    func cantTell() throws {
        try listHasCamera(password: true)
        items.locked = [camera.id.uuidString]
        let home = launch()
        #expect(home.screen == .app)
        items.locked = []
        home.refresh()
        #expect(home.screen == .whatsNew)
        list.write(Data("not a list".utf8))
        #expect(launch().screen == .app)
    }
    @Test("leaving the demo throws it away and goes back to the wizard")
    func demo() async throws {
        let folder = try SampleFolder()
        // Its last use would delete the files.
        defer { withExtendedLifetime(folder) {} }
        let home = launch(footage: folder.url)
        await home.openDemo()
        #expect(home.current !== home.store)
        #expect(home.current.cameras.map(\.id) == [DemoHome.cameraID])
        home.current.rename(DemoHome.cameraID, to: "Mine")
        home.refresh()
        #expect(home.demo != nil)
        home.leaveDemo()
        #expect(home.current === home.store)
        #expect(home.screen == .setup)
        #expect(home.setupPath.isEmpty)
        #expect(home.store.cameras.isEmpty)
        #expect(list.read() == nil)
        #expect(items.local.isEmpty)
        await home.openDemo()
        home.leaveDemo(toSetUp: true)
        #expect(home.setupPath == [.find])
    }
    @Test("steps with nothing to do are left out")
    func steps() {
        func path(from first: SetupStep, _ facts: SetupStep.Facts) -> [SetupStep] {
            Array(sequence(first: first) { $0.next(facts) })
        }
        #expect(path(from: .find, .init(ready: 1)) == [.find, .alerts, .alwaysOnMac, .sharing, .away])
        #expect(path(from: .find, .init(ready: 1, offersMac: false)) == [.find, .alerts, .sharing, .away])
        #expect(path(from: .find, .init(ready: 1, offersSharing: false)) == [.find, .alerts, .alwaysOnMac, .away])
        #expect(path(from: .find, .init(ready: 1, offersMac: false, offersSharing: false)) == [.find, .alerts, .away])
        #expect(path(from: .find, .init()) == [.find])
        #expect(path(from: .passwords, .init(needPassword: 2)) == [.passwords])
        #expect(path(from: .passwords, .init(ready: 1, needPassword: 1)).prefix(2) == [.passwords, .alerts])
        #expect(SetupStep.first(.init(ready: 1, needPassword: 1), progress: .never) == .passwords)
        #expect(SetupStep.first(.init(ready: 2), progress: .finished) == .find)
    }
    @Test("only video counts as proof", arguments: [
        (.disconnected, 0, false, .connecting), (.connecting, 1, false, .connecting),
        (.connected, 1, false, .waitingForVideo), (.connected, 4, true, .live),
        (.connected, 0, false, .nothingOnline), (.error("Wrong password"), 0, false, .failed("Wrong password")),
        (.error("Lost"), 1, true, .failed("Lost")),
    ] as [(ConnectionStatus, Int, Bool, SignInProof)])
    func proof(status: ConnectionStatus, online: Int, isPlaying: Bool, expected: SignInProof) {
        #expect(SignInProof.of(status, online: online, isPlaying: isPlaying) == expected)
    }
}
