import Testing
import Foundation
@testable import AppShared

@Suite("Turning off Stream on Apple TV")
@MainActor
struct TVCredentialSyncTests {
    @Test("It goes off only when the passwords are gone from iCloud", arguments: [true, false])
    func offOnlyWhenRemoved(removed: Bool) async throws {
        let suite = "TVCredentialSyncTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: TVCredentialSync.enabledKey)
        let ids = [UUID(), UUID()]
        var asked: [UUID] = []

        let result = await TVCredentialSync.turnOff(cameraIDs: ids, defaults: defaults) {
            asked = $0
            return removed
        }

        #expect(result == removed)
        #expect(asked == ids)
        #expect(defaults.bool(forKey: TVCredentialSync.enabledKey) == !removed)
    }

    @Test("Passwords an older version left behind are removed until iCloud confirms")
    func leftoversAreRemoved() async throws {
        let suite = "TVCredentialSyncTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var attempts = 0
        func launch(removed: Bool) async {
            await TVCredentialSync.removeLeftovers(cameraIDs: [], defaults: defaults) { _ in
                attempts += 1
                return removed
            }
        }

        await launch(removed: true)
        #expect(attempts == 0, "never used")

        defaults.set(true, forKey: TVCredentialSync.enabledKey)
        await launch(removed: true)
        #expect(attempts == 0, "still on")

        defaults.set(false, forKey: TVCredentialSync.enabledKey)
        await launch(removed: false)
        #expect(!defaults.bool(forKey: TVCredentialSync.enabledKey))
        await launch(removed: true)
        await launch(removed: true)
        #expect(attempts == 2, "retried once, then done")
    }
}
