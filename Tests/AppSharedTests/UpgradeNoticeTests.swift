import Testing
@testable import AppShared

@Suite("Upgrade notice")
struct UpgradeNoticeTests {
    @Test("Shown once, and only below 27")
    func gate() {
        #expect(UpgradeNotice.shouldShow(osMajorVersion: 26, alreadySeen: false))
        #expect(!UpgradeNotice.shouldShow(osMajorVersion: 26, alreadySeen: true))
        #expect(!UpgradeNotice.shouldShow(osMajorVersion: 27, alreadySeen: false))
    }
    @Test("Everyone is told when this version stops opening", arguments: UpgradeNotice.Device.allCases)
    func expiry(device: UpgradeNotice.Device) {
        #expect(UpgradeNotice.message(for: device).contains("90 days"))
    }
    @Test("Intel Macs are not sent to Software Update")
    func intel() {
        let text = UpgradeNotice.message(for: .intelMac)
        #expect(text.contains("can't run macOS 27"))
        #expect(!text.contains("Software Update"))
    }
    @Test("iPad names the models that can't update")
    func iPad() {
        #expect(UpgradeNotice.message(for: .iPad).contains("iPad (8th generation)"))
    }
    #if os(macOS)
    @Test("A Mac is told apart by its processor")
    @MainActor
    func macDevice() {
        let device = UpgradeNotice.currentDevice
        #expect(device == .intelMac || device == .appleSiliconMac)
        #if arch(arm64)
        #expect(device == .appleSiliconMac)
        #endif
    }
    #endif
}
