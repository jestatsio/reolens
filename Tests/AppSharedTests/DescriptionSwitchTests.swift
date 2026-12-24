import Foundation
import Testing
@testable import AppShared

@MainActor
final class FakeSyncedValues: SyncedValues {
    var values: [String: Any] = [:]
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}
@MainActor
@Suite("The AI descriptions switch") final class DescriptionSwitchTests {
    let synced = FakeSyncedValues(), deletions = Counter()   // Counter is in PollManagerTests.swift
    // A path as the suite name keeps the settings file out of ~/Library/Preferences.
    let suite = FileManager.default.temporaryDirectory.appending(path: "switch-\(UUID().uuidString)").path
    let local: UserDefaults
    init() { local = UserDefaults(suiteName: suite)! }
    deinit {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(atPath: suite + ".plist")
    }
    func makeSwitch() -> DescriptionSwitch {
        DescriptionSwitch(synced: synced, local: local, deleteSaved: { [deletions] in await deletions.increment() })
    }
    @Test("off until someone turns it on, then shared with iCloud and remembered here") func turnsOn() async {
        let feature = makeSwitch()
        await feature.readSynced()
        #expect(!feature.isOn)
        await feature.set(true)
        #expect(synced.values[DescriptionSwitch.key] as? Bool == true)
        #expect(makeSwitch().isOn)
    }
    @Test("turning it off, here or on another device, deletes the saved text", arguments: [true, false])
    func turnsOff(here: Bool) async {
        let feature = makeSwitch()
        await feature.set(true)
        #expect(await deletions.value == 0)
        if here { await feature.set(false) } else {
            synced.values[DescriptionSwitch.key] = false
            await feature.readSynced()
        }
        #expect(!feature.isOn)
        #expect(synced.values[DescriptionSwitch.key] as? Bool == false)
        #expect(await deletions.value == 1)
    }
    @Test("a missing iCloud value, as after signing out, changes nothing") func missingValue() async {
        let feature = makeSwitch()
        await feature.set(true)
        synced.values = [:]
        await feature.readSynced()
        #expect(feature.isOn)
        #expect(await deletions.value == 0)
    }
}
