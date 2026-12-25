import Testing
@testable import AppShared

@Suite("What Settings says about AI Descriptions") struct DescriptionStatusTests {
    @Test("on, off or why not", arguments: [
        (false, DescriptionAvailability.available, nil as String?, "Off", nil as String?, true),
        (true, .available, nil, "On", "Written on this device", true),
        (true, .available, "Mac mini", "On", "Written by Mac mini", true),
        (true, .notSupported, "Mac mini", "On", "Written by Mac mini", true),
        (false, .notSupported, "Mac mini", "Off", nil, true),
        (false, .notSupported, nil, "Needs Apple Intelligence", nil, false),
        (true, .notSupported, nil, "Needs Apple Intelligence", nil, true),
        (false, .appleIntelligenceOff, nil, "Apple Intelligence is off", nil, false),
        (false, .gettingReady, nil, "Getting ready", nil, false),
    ]) func status(isOn: Bool, here: DescriptionAvailability, mac: String?, summary: String, writer: String?, canChange: Bool) {
        let status = DescriptionStatus(isOn: isOn, here: here, describingMac: mac)
        #expect(status.summary == summary)
        #expect(status.writer == writer)
        #expect(status.canChange == canChange)
        #expect((status.reason == nil) == ["On", "Off"].contains(summary))
    }
    @Test("the switch says where it applies") func explanation() {
        #expect(DescriptionStatus.explanation(hasICloud: true).contains("on all your devices"))
        #expect(DescriptionStatus.explanation(hasICloud: false).contains("on this device only"))
    }
}
