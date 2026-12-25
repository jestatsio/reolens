import Foundation
import Testing
@testable import AppShared

/// What the old "Stream on Apple TV" switch left on a device.
private enum OldSwitch: CaseIterable { case on, never, savedFalse }

/// One person's iCloud, in memory.
@MainActor private final class FakeICloud {
    var keychain: [UUID: String] = [:], appleTV: [UUID: String] = [:], removals = 0
}

@MainActor private final class Device {
    let camera = UUID(), defaults = MemoryDefaults(), iCloud: FakeICloud
    var online = true, refused = 0    // passwords iCloud Keychain refuses
    init(_ iCloud: FakeICloud = FakeICloud(), keychain: Bool = false, appleTV: OldSwitch = .never) {
        self.iCloud = iCloud
        if keychain { defaults.set(true, forKey: Keychain.syncDefaultsKey) }
        if appleTV != .never { defaults.set(appleTV == .on, forKey: TVCredentialSync.enabledKey) }
    }
    var settings: [Bool?] { [Keychain.syncDefaultsKey, TVCredentialSync.enabledKey].map { defaults.object(forKey: $0) as? Bool } }
    var status: String {
        PasswordsSettings.status(setup: PasswordSharing.setup(defaults: defaults), appleTV: TVCredentialSync.copy(defaults: defaults),
                                 uploadFailed: false, iCloud: .ready).text
    }
    func upload() -> Bool { if online { iCloud.appleTV[camera] = "pw" }; return online }
    func remove() -> Bool { if online { iCloud.appleTV = [:]; iCloud.removals += 1 }; return online }
    func open() async { _ = await TVCredentialSync.uploadIfOn(defaults: defaults) { self.upload() } }
    /// 0.10.4 takes a saved `false` as "remove everything", also what other devices shared.
    func openVersion0_10_4() {
        if defaults.bool(forKey: TVCredentialSync.enabledKey) { _ = upload() }
        else if defaults.object(forKey: TVCredentialSync.enabledKey) != nil, remove() { defaults.removeObject(forKey: TVCredentialSync.enabledKey) }
    }
    func turnOn() async -> [PasswordSharing.Problem] {
        await PasswordSharing.turnOn(defaults: defaults, moveToKeychain: {
            defaults.set(refused == 0, forKey: Keychain.syncDefaultsKey)
            if refused == 0 { iCloud.keychain[camera] = "pw" }
            return refused
        }, upload: { self.upload() })
    }
    func turnOff() async -> [PasswordSharing.Problem] {
        await PasswordSharing.turnOff(cameraIDs: [camera], defaults: defaults, saveHere: {
            defaults.set(false, forKey: Keychain.syncDefaultsKey)
            return 0
        }, remove: { _ in self.remove() })
    }
    func pressRemove() async -> Bool { await TVCredentialSync.turnOff(cameraIDs: [camera], defaults: defaults) { _ in self.remove() } }
}

@Suite("Share camera passwords", .serialized) @MainActor struct PasswordSharingTests {
    @Test("Opening 0.11 changes no setting and removes nothing", arguments: [true, false], OldSwitch.allCases)
    fileprivate func update(keychain: Bool, appleTV: OldSwitch) async {
        let device = Device(keychain: keychain, appleTV: appleTV)
        device.iCloud.appleTV[UUID()] = "from another device"
        let before = device.settings
        await device.open()
        #expect(device.settings == before)
        #expect(device.iCloud.removals == 0)
        #expect(device.iCloud.appleTV.count == (appleTV == .on ? 2 : 1))
        #expect(device.iCloud.keychain.isEmpty)
    }
    @Test("Two devices, every combination, one still on 0.10.4", arguments: OldSwitch.allCases, OldSwitch.allCases)
    fileprivate func twoDevices(new: OldSwitch, old: OldSwitch) async {
        let iCloud = FakeICloud()
        let a = Device(iCloud, appleTV: new), b = Device(iCloud, appleTV: old)
        await a.open()
        b.openVersion0_10_4()
        await a.open()    // an hour later
        #expect((iCloud.appleTV[a.camera] != nil) == (new == .on), "Apple TV has what the new device shares")
        #expect((iCloud.appleTV[b.camera] != nil) == (old == .on), "and what the old device shares")
        b.openVersion0_10_4()
        #expect(iCloud.removals == (old == .savedFalse ? 1 : 0), "only 0.10.4 removes by itself, and once")
    }
    @Test("What each old combination says", arguments: [
        (false, OldSwitch.never, SetupState.off, "This device only"), (true, .never, .partial, "Partly set up"),
        (false, .on, .partial, "Partly set up"), (true, .on, .on, "Synced"),
        (false, .savedFalse, .off, "Old copy in iCloud"), (true, .savedFalse, .partial, "Old copy in iCloud"),
    ])
    fileprivate func status(keychain: Bool, appleTV: OldSwitch, setup: SetupState, text: String) {
        let device = Device(keychain: keychain, appleTV: appleTV)
        #expect(PasswordSharing.setup(defaults: device.defaults) == setup)
        #expect(device.status == text)
    }
    @Test("Turning it on, or Finish, shares both ways at once", arguments: [true, false], OldSwitch.allCases)
    fileprivate func on(keychain: Bool, appleTV: OldSwitch) async {
        let device = Device(keychain: keychain, appleTV: appleTV)
        device.refused = keychain ? 1 : 0    // passwords already in iCloud Keychain aren't moved again
        #expect(await device.turnOn() == [])
        #expect(device.settings == [true, true])
        #expect(device.iCloud.appleTV[device.camera] == "pw", "uploaded now, not at the next launch")
    }
    @Test("If iCloud Keychain refuses a password, nothing goes to Apple TV") func refused() async {
        let device = Device()
        device.refused = 2
        #expect(await device.turnOn() == [.keychainRefused(2)])
        #expect(PasswordSharing.setup(defaults: device.defaults) == .off)
        #expect(device.iCloud.appleTV.isEmpty)
    }
    @Test("Turned on without a connection: uploaded once there is one") func onOffline() async {
        let device = Device()
        device.online = false
        #expect(await device.turnOn() == [.appleTVCopyNotSaved])
        device.online = true
        await device.open()
        #expect(device.iCloud.appleTV[device.camera] == "pw")
    }
    @Test("Turning it off removes the Apple TV copy and keeps iCloud Keychain") func off() async {
        let device = Device()
        _ = await device.turnOn()
        #expect(await device.turnOff() == [])
        #expect(device.iCloud.appleTV.isEmpty)
        #expect(device.iCloud.keychain[device.camera] == "pw")
        #expect(device.settings == [false, nil])
        #expect(device.status == "This device only")
    }
    @Test("Turned off without a connection: it says so, and only Remove removes") func offOffline() async {
        let iCloud = FakeICloud()
        let a = Device(iCloud), b = Device(iCloud)
        _ = await a.turnOn()
        a.online = false
        #expect(await a.turnOff() == [.appleTVCopyNotRemoved])
        #expect(a.status == "Old copy in iCloud")
        a.online = true
        _ = await b.turnOn()    // meanwhile another device starts sharing
        await a.open()
        #expect(iCloud.appleTV[b.camera] == "pw")
        #expect(await a.pressRemove())
        #expect(iCloud.appleTV.isEmpty)
        #expect(a.status == "This device only")
    }
    @Test("Sharing only with iCloud Keychain: turning it off removes nothing for Apple TV") func offWithoutACopy() async {
        let device = Device(keychain: true)
        device.iCloud.appleTV[UUID()] = "from another device"
        #expect(await device.turnOff() == [])
        #expect(device.iCloud.removals == 0)
        #expect(device.settings == [false, nil])
    }
    @Test("What needs attention") func attention() {
        func status(_ appleTV: TVCredentialSync.Copy, failed: Bool, _ iCloud: ICloudState) -> GroupStatus {
            PasswordsSettings.status(setup: .on, appleTV: appleTV, uploadFailed: failed, iCloud: iCloud)
        }
        #expect(status(.on, failed: true, .accountChanged) == GroupStatus("iCloud account changed", needsAttention: true))
        #expect(status(.on, failed: true, .ready) == GroupStatus("Apple TV copy not saved", needsAttention: true))
        #expect(status(.on, failed: false, .ready) == GroupStatus("Synced"))
        #expect(status(.none, failed: true, .accountChanged) == GroupStatus("Synced"), "only the Apple TV copy goes there")
    }
    @Test("Remove leaves iCloud Keychain sharing on") func removeKeepsKeychain() async {
        let device = Device(keychain: true, appleTV: .savedFalse)
        #expect(await device.pressRemove())
        #expect(device.settings == [true, nil])
    }
    @Test("Off on one device: another that still shares uploads again") func offOnOneDevice() async {
        let iCloud = FakeICloud()
        let a = Device(iCloud), b = Device(iCloud)
        _ = await (a.turnOn(), b.turnOn(), a.turnOff())
        await a.open()
        await b.open()
        #expect(iCloud.appleTV == [b.camera: "pw"])
    }
}
