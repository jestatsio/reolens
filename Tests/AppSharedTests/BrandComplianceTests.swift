import Foundation
import Testing
@testable import AppShared

@Suite("Brand and App Store compliance copy")
struct BrandComplianceTests {
    @Test("legal URLs point to live reolens.io privacy and support pages")
    func legalURLs() {
        #expect(AppLegalLinks.privacyPolicyURL.absoluteString == "https://reolens.io/privacy")
        #expect(AppLegalLinks.supportURL.absoluteString == "https://reolens.io/support")
    }

    @Test("disclaimers state independence and trademark ownership")
    func disclaimers() {
        #expect(AppLegalLinks.shortDisclaimer.localizedCaseInsensitiveContains("not affiliated"))
        #expect(AppLegalLinks.fullDisclaimer.localizedCaseInsensitiveContains("J&E Stats"))
        #expect(AppLegalLinks.fullDisclaimer.localizedCaseInsensitiveContains("not affiliated"))
        #expect(AppLegalLinks.fullDisclaimer.localizedCaseInsensitiveContains("trademark"))
    }

    @Test("connect failure copy avoids internal Baichuan protocol name")
    func connectFailureCopyScrubbed() {
        let bothRefused = ConnectFailureMessage.text(for: .refusedPort, bothWebPortsRefused: true)
        #expect(!bothRefused.localizedCaseInsensitiveContains("baichuan"))
        #expect(bothRefused.contains("local protocol port"))
    }
}
