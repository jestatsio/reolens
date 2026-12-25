import Foundation
import Testing
@testable import AppShared

/// The Mac app's side, in memory.
@MainActor private final class FakeMac {
    static let keys = [AppPreferences.runAsHubKey, MotionEventRelaySettings.publisherEnabledKey, AlwaysOnMacSwitch.menuBarModeKey]
    let defaults = MemoryDefaults()
    var login: AlwaysOnMacSwitch.LoginItem
    var registered = AlwaysOnMacSwitch.LoginItem.on    // the status after asking to start at login
    var refuses = false, calls: [String] = []
    init(on parts: [Bool] = [false, false, false], login: AlwaysOnMacSwitch.LoginItem = .off) {
        self.login = login
        for (key, on) in zip(Self.keys, parts) where on { defaults.set(true, forKey: key) }
    }
    func makeSwitch() -> AlwaysOnMacSwitch {
        AlwaysOnMacSwitch(actions: .init(
            watchAndRelay: { [self] on in calls.append("watch \(on)"); Self.keys.prefix(2).forEach { defaults.set(on, forKey: $0) } },
            menuBar: { [self] on in calls.append("menuBar \(on)"); defaults.set(on, forKey: Self.keys[2]) },
            loginItem: { [self] in login },
            setLoginItem: { [self] on in
                calls.append("login \(on)")
                if refuses { throw CocoaError(.featureUnsupported) }
                login = on ? registered : .off
            }
        ), defaults: defaults)
    }
}

@Suite("Always-on Mac") @MainActor struct AlwaysOnMacTests {
    @Test("An update turns nothing on, whatever was on before", arguments: 0..<16) func update(bits: Int) {
        let parts = (0..<4).map { bits & (1 << $0) != 0 }
        let mac = FakeMac(on: parts, login: parts[3] ? .on : .off)
        let sut = mac.makeSwitch()
        sut.refresh()
        #expect(mac.calls.isEmpty)
        #expect(FakeMac.keys.map { mac.defaults.bool(forKey: $0) } == Array(parts.prefix(3)))
        #expect(sut.setup == SetupState(parts))
        #expect(FakeMac.keys[2] == "com.reolens.menuBarMode", "saved where 0.10 saved it")
    }
    @Test("A Hub from 0.10 says what is missing, and Finish adds it") func finish() {
        let mac = FakeMac(on: [true, true, false])
        let sut = mac.makeSwitch()
        #expect(sut.missing == [.menuBar, .login])
        sut.set(true)
        #expect(sut.setup == .on)
    }
    @Test("Refused at login: the other three stay on, and it says so") func refused() {
        let mac = FakeMac()
        mac.refuses = true
        let sut = mac.makeSwitch()
        sut.set(true)
        #expect(sut.loginRefused)
        #expect(sut.missing == [.login])
    }
    @Test("Waiting for approval counts as on, and is asked for once") func needsApproval() {
        let mac = FakeMac()
        mac.registered = .needsApproval
        let sut = mac.makeSwitch()
        sut.set(true)
        sut.set(true)
        #expect(sut.setup == .on)
        #expect(sut.loginItem == .needsApproval)
        #expect(mac.calls.count { $0 == "login true" } == 1)
    }
    @Test("Off turns off all four, also a login item that waits for approval", arguments: [AlwaysOnMacSwitch.LoginItem.on, .needsApproval])
    func off(login: AlwaysOnMacSwitch.LoginItem) {
        let mac = FakeMac(on: [true, true, true], login: login)
        let sut = mac.makeSwitch()
        sut.set(false)
        #expect(mac.calls == ["watch false", "menuBar false", "login false"])
        #expect(sut.setup == .off)
    }
    @Test("A login item that can't be removed is not reported as off") func removalRefused() {
        let mac = FakeMac(on: [true, true, true], login: .on)
        mac.refuses = true
        let sut = mac.makeSwitch()
        sut.set(false)
        #expect(sut.loginRefused)
        #expect(sut.missing == [.watch, .relay, .menuBar])
    }
    @Test("After a refusal, a change in System Settings clears the message", arguments: [true, false])
    func fixedOutside(turnedOn: Bool) {
        let mac = FakeMac(login: turnedOn ? .off : .on)
        mac.refuses = true
        let sut = mac.makeSwitch()
        sut.set(turnedOn)
        sut.refresh()
        #expect(sut.loginRefused, "nothing changed yet")
        mac.login = turnedOn ? .on : .off
        sut.refresh()
        #expect(!sut.loginRefused)
    }
    @Test("A login item switched off in System Settings is noticed") func changedOutside() {
        let mac = FakeMac(on: [true, true, true], login: .on)
        let sut = mac.makeSwitch()
        mac.login = .off
        sut.refresh()
        #expect(sut.missing == [.login])
    }
}

@Suite("Always-on Mac status") struct AlwaysOnMacStatusTests {
    private func status(
        _ setup: SetupState = .on, _ iCloud: ICloudState = .ready, types: Bool = true, muted: Bool = false,
        cameras: [CameraReach] = [.connected(online: 5, of: 5)], login: AlwaysOnMacSwitch.LoginItem = .on
    ) -> GroupStatus {
        AlwaysOnMacSettings.status(setup: setup, iCloud: iCloud, anyEventType: types, allCamerasMuted: muted, cameras: cameras, loginItem: login)
    }
    @Test("Off, partly set up, working") func setup() {
        #expect(status(.off, .unavailable, cameras: []) == GroupStatus("Off"))
        #expect(status(.partial) == GroupStatus("Partly set up", needsAttention: true))
        #expect(status(cameras: [.connecting]) == GroupStatus("Connecting"))
        #expect(status(cameras: [.notConnected]) == GroupStatus("Connecting"))
        #expect(status() == GroupStatus("Working"))
    }
    @Test("Says Working only when alerts can go out") func problems() {
        func problem(_ text: String) -> GroupStatus { GroupStatus(text, needsAttention: true) }
        #expect(status(.on, .unavailable) == problem("iCloud isn't available"))
        #expect(status(.on, .accountChanged) == problem("iCloud account changed"))
        #expect(status(types: false) == problem("No event types on"))
        #expect(status(muted: true) == problem("All cameras muted"))
        #expect(status(cameras: []) == problem("No cameras"))
        #expect(status(cameras: [.connected(online: 1, of: 1), .needsPassword]) == problem("1 camera needs a password"))
        #expect(status(cameras: [.connected(online: 1, of: 1), .failed]) == problem("1 camera is offline"))
        #expect(status(cameras: [.connected(online: 3, of: 5)]) == problem("2 cameras are offline"))
        #expect(status(login: .needsApproval) == problem("Can't start at login"))
    }
}
