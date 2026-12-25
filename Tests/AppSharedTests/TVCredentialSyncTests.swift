import Foundation
import ReolinkAPI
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

@Suite("What Apple TV gets")
@MainActor
struct AppleTVSharingTests {
    @Test("Each camera with a password on this device, with what the TV needs to connect")
    func credentials() throws {
        var porch = CameraEntry(displayName: "Porch", host: "10.0.0.5", port: 443, username: "admin", useHTTPS: true, preferredCodec: .h265)
        porch.tlsFingerprint = "abc="
        porch.channelOrder = [2, 0]
        let yard = CameraEntry(displayName: "Yard", host: "10.0.0.6", username: "admin")

        let shared = TVCredentialSync.credentials(for: [porch, yard]) { $0 == porch.id ? "pw" : nil }

        #expect(shared == [CameraCredential(cameraID: porch.id, password: "pw", camera: .init(
            displayName: "Porch", host: "10.0.0.5", port: 443, username: "admin", useHTTPS: true,
            tlsFingerprint: "abc=", preferredCodec: .h265, channelOrder: [2, 0]))])
    }

    @Test("A camera removed while offline is removed from iCloud later")
    func removalIsRetried() async throws {
        let defaults = MemoryDefaults()
        var asked: [[UUID]] = []
        func remove(_ ids: [UUID], online: Bool) async {
            await TVCredentialSync.remove(ids, inUse: { [] }, defaults: defaults) {
                asked.append($0)
                return online
            }
        }
        let porch = UUID()

        await remove([], online: true)
        #expect(asked.isEmpty, "nothing to remove")

        await remove([porch], online: false)
        await remove([], online: true)
        await remove([], online: true)
        #expect(asked == [[porch], [porch]], "retried once, then done")
    }

    @Test("A camera that came back keeps its record")
    func cameBack() async {
        let defaults = MemoryDefaults()
        let porch = UUID(), yard = UUID()
        await TVCredentialSync.remove([porch], inUse: { [] }, defaults: defaults) { _ in false }
        var asked: [[UUID]] = []
        await TVCredentialSync.remove([yard], inUse: { [porch] }, defaults: defaults) { asked.append($0); return true }
        await TVCredentialSync.remove([], inUse: { [porch] }, defaults: defaults) { asked.append($0); return true }
        #expect(asked == [[yard]])
        #expect(defaults.object(forKey: TVCredentialSync.removalsKey) == nil)
    }

    @Test("A camera removed while another one is being deleted isn't forgotten")
    func removedMeanwhile() async {
        let defaults = MemoryDefaults()
        let porch = UUID(), yard = UUID()
        var second: Task<Void, Never>?
        await TVCredentialSync.remove([porch], inUse: { [] }, defaults: defaults) { _ in
            let task = Task { await TVCredentialSync.remove([yard], inUse: { [] }, defaults: defaults) { _ in false } }
            second = task
            while defaults.stringArray(forKey: TVCredentialSync.removalsKey)?.contains(yard.uuidString) != true { await Task.yield() }
            return true
        }
        await second?.value
        #expect(defaults.stringArray(forKey: TVCredentialSync.removalsKey) == [yard.uuidString])
    }

    @Test("An upload that waits while sharing is turned off doesn't happen")
    func turnedOffWhileWaiting() async {
        let defaults = MemoryDefaults()
        defaults.set(true, forKey: TVCredentialSync.enabledKey)
        var waiting: Task<Bool, Never>?
        _ = await TVCredentialSync.uploadIfOn(defaults: defaults) {
            let task = Task { await TVCredentialSync.uploadIfOn(defaults: defaults) { defaults.set(true, forKey: "uploaded"); return true } }
            waiting = task
            await Task.yield()
            defaults.set(false, forKey: TVCredentialSync.enabledKey)
            return true
        }
        _ = await waiting?.value
        #expect(defaults.object(forKey: "uploaded") == nil)
    }
}
