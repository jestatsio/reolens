import Foundation
import Security
import Testing
@testable import AppShared

@Suite("What the app opens with")
struct FirstScreenTests {
    /// Has a password (nil: can't tell), how far setup got, What's New seen.
    @Test("every combination", arguments: [
        (nil, .never, false, .app), (nil, .never, true, .app),
        (nil, .started, false, .app), (nil, .started, true, .app),
        (nil, .finished, false, .app), (nil, .finished, true, .app),
        (false, .never, false, .setup), (false, .never, true, .setup),
        (false, .started, false, .setup), (false, .started, true, .setup),
        (false, .finished, false, .app), (false, .finished, true, .app),
        (true, .never, false, .whatsNew),    // updated from 0.10
        (true, .never, true, .app),
        (true, .started, false, .setup), (true, .started, true, .setup),
        (true, .finished, false, .whatsNew), // a later version's What's New
        (true, .finished, true, .app),
    ] as [(Bool?, FirstScreen.Progress, Bool, FirstScreen)])
    func rule(hasPassword: Bool?, progress: FirstScreen.Progress, whatsNewSeen: Bool, expected: FirstScreen) {
        #expect(FirstScreen.choose(hasPassword: hasPassword, progress: progress, whatsNewSeen: whatsNewSeen) == expected)
    }
    @Test("a password on either side counts, and no password is read")
    func eitherSide() {
        let a = UUID(), b = UUID()
        let items = FakeItems()
        #expect(Keychain.hasAnyPassword(for: [], items: items) == false)
        #expect(Keychain.hasAnyPassword(for: [a, b], items: items) == false)
        items.synced = [b.uuidString: "x"]
        #expect(Keychain.hasAnyPassword(for: [a, b], items: items) == true)
        items.synced = [:]; items.local = [a.uuidString: "x"]
        #expect(Keychain.hasAnyPassword(for: [a, b], items: items) == true)
        #expect(Keychain.hasAnyPassword(for: [b], items: items) == false)
        #expect(items.reads == 0)
    }
    @Test("a Keychain that can't answer is not an empty one")
    func locked() {
        let a = UUID(), b = UUID()
        let items = FakeItems()
        items.locked = [a.uuidString]
        #expect(Keychain.hasAnyPassword(for: [a], items: items) == nil)
        #expect(Keychain.hasAnyPassword(for: [a, b], items: items) == nil)
        items.local = [b.uuidString: "x"]
        #expect(Keychain.hasAnyPassword(for: [a, b], items: items) == true)
    }
    @Test("what the system's answers mean", arguments: [
        (errSecSuccess, true as Bool?), (errSecItemNotFound, false), (errSecMissingEntitlement, false),
        (errSecInteractionNotAllowed, nil), (errSecNotAvailable, nil), (errSecAuthFailed, nil),
    ])
    func statuses(status: OSStatus, expected: Bool?) {
        #expect(SystemKeychainItems.exists(status) == expected)
    }
}
