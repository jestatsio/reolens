import Testing
@testable import AppShared

@Suite("Advanced settings") struct AdvancedSettingsTests {
    @Test("The Local API is never hidden while it is on", arguments: [
        (false, false, false), (true, false, true), (false, true, true), (true, true, true),
    ])
    func localAPI(developerMode: Bool, isOn: Bool, expected: Bool) {
        #expect(AppPreferences.showsLocalAPI(developerMode: developerMode, isOn: isOn) == expected)
    }
}
