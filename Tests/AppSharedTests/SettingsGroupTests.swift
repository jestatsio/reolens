import AppKit
import Foundation
import ReolinkAPI
import Testing
import os
@testable import AppShared

@Suite("Settings groups") struct SettingsGroupTests {
    @Test("The groups, in the order they are shown") func order() {
        #expect(SettingsGroup.allCases.map(\.title) == [
            "Cameras", "Alerts", "Always-on Mac", "AI Descriptions", "Viewing", "iCloud & Passwords", "Advanced", "About"])
    }
    @Test("Every symbol exists", arguments: SettingsGroup.allCases) func symbols(group: SettingsGroup) {
        #expect(NSImage(systemSymbolName: group.systemImage, accessibilityDescription: nil) != nil)
    }
    @Test("One switch over several parts", arguments: [
        ([false, false], SetupState.off), ([true, false], .partial), ([false, true], .partial), ([true, true], .on),
    ])
    func setup(parts: [Bool], expected: SetupState) {
        #expect(SetupState(parts) == expected)
    }
    @Test("What iCloud allows", arguments: [
        (true, CloudKitAccountIdentityGuard.Decision.allow, ICloudState.ready), (true, .enrollAndAllow(hash: "a"), .ready),
        (true, .accountChanged, .accountChanged), (true, .unavailable, .unavailable), (false, .allow, .unavailable),
    ])
    func iCloud(canUse: Bool, decision: CloudKitAccountIdentityGuard.Decision, expected: ICloudState) {
        #expect(ICloudState(canUseCloudKit: canUse, decision: decision) == expected)
    }
    @Test("What a camera's connection means") func reach() {
        let on = ChannelStatus(channel: 0, name: "Porch", online: 1, typeInfo: nil)
        let asleep = ChannelStatus(channel: 1, name: "Yard", online: 0, typeInfo: nil, sleep: 1)
        let gone = ChannelStatus(channel: 2, name: "Shed", online: 0, typeInfo: nil)
        #expect(CameraReach(status: nil, channels: []) == .needsPassword)
        #expect(CameraReach(status: .disconnected, channels: []) == .notConnected)
        #expect(CameraReach(status: .connecting, channels: []) == .connecting)
        #expect(CameraReach(status: .error("x"), channels: [on]) == .failed)
        #expect(CameraReach(status: .connected, channels: []) == .connected(online: 1, of: 1))
        #expect(CameraReach(status: .connected, channels: [on, asleep, gone]) == .connected(online: 2, of: 3))
    }
    @Test("iPhone and iPad list every group once, in the same order") func sections() {
        #expect(SettingsGroup.sections.flatMap(\.self) == SettingsGroup.allCases)
    }
    @Test("Asking again after an account change saves nothing new") func askAgain() {
        let defaults = MemoryDefaults()
        defaults.set("old", forKey: CloudKitAccountIdentityGuard.storedTokenHashKey)
        let saves = OSAllocatedUnfairLock(initialState: 0)
        let watcher = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { _ in saves.withLock { $0 += 1 } }
        defer { NotificationCenter.default.removeObserver(watcher) }
        for _ in 0..<3 {
            #expect(CloudKitAccountIdentityGuard.decide(defaults: defaults, liveHash: "new") == .accountChanged)
        }
        #expect(CloudKitAccountIdentityGuard.trustChangedFlag(defaults: defaults))
        #expect(saves.withLock { $0 } == 1)
    }
    @Test("Settings are saved where 0.10 saved them") @MainActor func keys() {
        #expect([AppPreferences.runAsHubKey, MotionEventRelaySettings.publisherEnabledKey, MotionEventRelaySettings.subscriberEnabledKey,
                 Keychain.syncDefaultsKey, TVCredentialSync.enabledKey, GridPreviewSetting.liveGridDefaultsKey,
                 BackgroundDownloadPreferences.allowCellularKey]
            == ["runAsHub", "cloudKitRelay.publisherEnabled", "cloudKitRelay.subscriberEnabled", "iCloudKeychainSync",
                "tvOSCredentialSync", "liveGridPreviews", "bookmarkDL.allowCellular"].map { "com.reolens.\($0)" })
    }

    @Test("Search finds a group by its name or by a setting in it", arguments: [
        ("", SettingsGroup.allCases),
        ("  ", SettingsGroup.allCases),
        ("viewing", [.viewing]),
        ("apple tv", [.passwords]),
        ("schedule", [.cameras]),
        ("password", [.cameras, .passwords]),
        ("zzz", []),
    ] as [(String, [SettingsGroup])])
    func search(text: String, expected: [SettingsGroup]) {
        #expect(SettingsGroup.allCases.filter { $0.matches(search: text) } == expected)
    }
}
