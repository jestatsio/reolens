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
}
