import Foundation
import Testing
@testable import AppShared

@Suite("Turning off the Apple TV copy") @MainActor struct TVCredentialSyncTests {
    let defaults = MemoryDefaults()
    init() {
        defaults.set(true, forKey: TVCredentialSync.enabledKey)
    }
    @Test("The setting is gone only when iCloud confirms", arguments: [true, false]) func goneOnlyWhenRemoved(removed: Bool) async {
        let ids = [UUID(), UUID()]
        var asked: [UUID] = []
        #expect(await TVCredentialSync.turnOff(cameraIDs: ids, defaults: defaults) { asked = $0; return removed } == removed)
        #expect(asked == ids)
        #expect(TVCredentialSync.copy(defaults: defaults) == (removed ? .none : .leftBehind))
    }
    @Test("Nothing is uploaded while the copy is being removed") func noUploadWhileRemoving() async {
        var uploads = 0
        _ = await TVCredentialSync.turnOff(cameraIDs: [], defaults: defaults) { [defaults] _ in
            await TVCredentialSync.uploadIfOn(defaults: defaults) { uploads += 1; return true }
        }
        #expect(uploads == 0)
    }
}
