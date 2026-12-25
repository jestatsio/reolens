import Foundation
import Testing
@testable import AppShared

@Suite("What the wizard still has to offer") struct SetupFactsTests {
    @Test("a step shows only if it can work and isn't done", arguments: [
        // this Mac's switch, another Mac, iCloud, sharing, offers Mac, offers sharing
        (.off, .unknown, .ready, .off, true, true),
        (.partial, .unknown, .ready, .partial, true, true),
        (.on, .unknown, .ready, .on, false, false),
        (.off, .unknown, .unavailable, .off, true, false),          // it still alerts on this Mac
        (nil, .noHubEverConfigured, .ready, .off, true, true),
        (nil, .online(name: "Mac mini"), .ready, .off, false, true),
        (nil, .offline(name: "Mac mini", lastSeen: .distantPast), .ready, .off, true, true),
        (nil, .noHubEverConfigured, .unavailable, .off, false, false),
        (nil, .noHubEverConfigured, .accountChanged, .off, false, false),
    ] as [(SetupState?, HubAvailability, ICloudState, SetupState, Bool, Bool)])
    func offers(mac: SetupState?, hub: HubAvailability, iCloud: ICloudState, sharing: SetupState, offersMac: Bool, offersSharing: Bool) {
        var facts = SetupStep.Facts(ready: 1)
        facts.offer(mac: mac, hub: hub, iCloud: iCloud, sharing: sharing)
        #expect(facts.offersMac == offersMac)
        #expect(facts.offersSharing == offersSharing)
    }
}
