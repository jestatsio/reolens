import Foundation
import Testing
@testable import AppShared

@Suite("The Mac's status on iPhone") struct MacStatusTests {
    @Test("What iPhone and iPad say about the Mac") func status() {
        func status(_ mac: HubAvailability, receiving: Bool = true) -> GroupStatus? {
            MacStatusSettings.status(mac: mac, receiving: receiving)
        }
        #expect(status(.unknown) == nil, "says nothing it doesn't know")
        #expect(status(.noHubEverConfigured) == GroupStatus("Not set up"))
        #expect(status(.roleOff(name: "Mac")) == GroupStatus("Off"))
        #expect(status(.online(name: "Mac")) == GroupStatus("Working"))
        #expect(status(.online(name: "Mac"), receiving: false) == GroupStatus("Alerts off here"))
        #expect(status(.offline(name: "Mac", lastSeen: .now)) == GroupStatus("Offline", needsAttention: true))
    }
}
