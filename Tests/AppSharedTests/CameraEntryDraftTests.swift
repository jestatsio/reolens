import Testing
import Foundation
@testable import AppShared

/// 0.9.0 C — the add-camera form used to build a `CameraEntry` from raw text
/// and append it blindly. `CameraEntryDraft` validates first, shared by both
/// platform views. These pin the rules (incl. AGENTS.md §3: reject embedded
/// credentials) without any UI.
@Suite("CameraEntryDraft validation")
struct CameraEntryDraftTests {

    private func draft(
        host: String = "192.168.1.50",
        port: String = "80",
        username: String = "admin",
        name: String = "Front Door"
    ) -> CameraEntryDraft {
        CameraEntryDraft(displayName: name, host: host, port: port, username: username)
    }

    private func errors(_ result: CameraEntryDraft.Result) -> [CameraEntryDraft.Field: String]? {
        if case .invalid(let e) = result { return e }
        return nil
    }

    @Test("a well-formed draft validates and trims its fields")
    func happyPath() {
        let result = draft(host: "  192.168.1.7 ", port: "443", username: " admin ", name: "  Yard ")
            .validate(existing: [])
        guard case .valid(let entry) = result else { Issue.record("expected valid"); return }
        #expect(entry.host == "192.168.1.7")
        #expect(entry.port == 443)
        #expect(entry.username == "admin")
        #expect(entry.displayName == "Yard")
    }

    @Test("an empty display name falls back to the host")
    func emptyNameFallsBackToHost() {
        let result = draft(name: "   ").validate(existing: [])
        guard case .valid(let entry) = result else { Issue.record("expected valid"); return }
        #expect(entry.displayName == "192.168.1.50")
    }

    @Test("a discovered control transport is carried into the stored entry (#76)")
    func controlTransportIsCarried() {
        let d = CameraEntryDraft(
            displayName: "CX410", host: "192.168.1.77", port: "80",
            username: "admin", controlTransport: .baichuan
        )
        guard case .valid(let entry) = d.validate(existing: []) else { Issue.record("expected valid"); return }
        #expect(entry.controlTransport == .baichuan)
        // Manual entry (no discovered transport) stays nil.
        let manual = draft().validate(existing: [])
        guard case .valid(let manualEntry) = manual else { Issue.record("expected valid"); return }
        #expect(manualEntry.controlTransport == nil)
    }

    @Test("invalid hosts are rejected", arguments: [
        "", "   ", "http://192.168.1.5", "https://cam.local", "192.168 1 5", "admin:pw@192.168.1.5",
    ])
    func invalidHosts(host: String) {
        let result = draft(host: host).validate(existing: [])
        #expect(errors(result)?[.host] != nil)
    }

    @Test("invalid ports are rejected", arguments: ["0", "65536", "70000", "abc", "", "-1"])
    func invalidPorts(port: String) {
        let result = draft(port: port).validate(existing: [])
        #expect(errors(result)?[.port] != nil)
    }

    @Test("an empty username is rejected")
    func emptyUsername() {
        let result = draft(username: "   ").validate(existing: [])
        #expect(errors(result)?[.username] != nil)
    }

    @Test("a duplicate host+port+username is flagged on the host field")
    func duplicateRejected() {
        let existing = [CameraEntry(displayName: "Existing", host: "192.168.1.50", port: 80, username: "admin")]
        let result = draft(host: "192.168.1.50", port: "80", username: "admin").validate(existing: existing)
        let hostError = errors(result)?[.host]
        #expect(hostError?.contains("already added") == true)
    }

    @Test("a different username at the same address is not a duplicate")
    func differentUserIsNotDuplicate() {
        let existing = [CameraEntry(displayName: "Existing", host: "192.168.1.50", port: 80, username: "admin")]
        let result = draft(host: "192.168.1.50", port: "80", username: "viewer").validate(existing: existing)
        if case .valid = result {} else { Issue.record("expected valid for a different username") }
    }

    @Test("field error strings never echo the typed host or credentials (§3)")
    func messagesAreStaticAndCredentialFree() {
        let result = draft(host: "admin:secret@10.9.9.9").validate(existing: [])
        let message = errors(result)?[.host] ?? ""
        #expect(!message.contains("10.9.9.9"))
        #expect(!message.contains("secret"))
        #expect(!message.contains("@"))
    }

    private func device(_ host: String, port: Int, name: String, _ transport: ControlTransport) -> DiscoveredDevice {
        DiscoveredDevice(
            host: host, port: port, displayName: name, kindHint: "Camera",
            confirmedReolink: true, controlTransport: transport
        )
    }

    @Test("picking a found camera fills the form and follows a second pick")
    func appliesDevice() {
        var form = draft(host: "", port: "80", name: "")
        form.apply(device("10.0.0.5", port: 8000, name: "Argus", .http))
        #expect(form.host == "10.0.0.5")
        #expect(form.port == "8000")
        #expect(form.displayName == "Argus")
        #expect(form.controlTransport == .http)

        form.apply(device("10.0.0.6", port: 9000, name: "Hub", .baichuan))
        #expect(form.displayName == "Hub")
        #expect(form.port == "80")
        #expect(form.controlTransport == .baichuan)
    }

    @Test("picking a found camera keeps a name the user typed")
    func keepsTypedName() {
        var form = draft(host: "", name: "Front Door")
        form.apply(device("10.0.0.5", port: 80, name: "Argus", .http))
        #expect(form.displayName == "Front Door")
    }

    @Test("a found camera with no name leaves the name field empty")
    func unnamedDeviceLeavesNameEmpty() {
        var form = draft(host: "", name: "")
        form.apply(device("10.0.0.5", port: 80, name: "Argus", .http))
        form.apply(device("10.0.0.6", port: 80, name: "10.0.0.6", .http))
        #expect(form.displayName.isEmpty)
    }

    @Test("editing the address drops the picked camera's connection type")
    func editingHostClearsTransport() {
        var form = draft(host: "")
        form.apply(device("10.0.0.5", port: 9000, name: "Argus", .baichuan))
        form.host = "10.0.0.5"
        #expect(form.controlTransport == .baichuan)
        form.host = "10.0.0.50"
        #expect(form.controlTransport == nil)
    }

    @Test("a found camera that is already in the list is refused")
    func foundDuplicateRejected() {
        let existing = [CameraEntry(displayName: "Existing", host: "10.0.0.5", port: 8000, username: "admin")]
        var form = draft(host: "")
        form.apply(device("10.0.0.5", port: 8000, name: "Argus", .http))
        #expect(errors(form.validate(existing: existing))?[.host] != nil)
    }

    @Test("HTTPS follows the scan, on and off again", arguments: [ControlTransport.http, .baichuan])
    func httpsFollowsScan(next: ControlTransport) {
        var form = draft(host: "")
        form.apply(device("10.0.0.5", port: 443, name: "Argus", .https))
        #expect(form.port == "443")
        #expect(form.useHTTPS)

        form.apply(device("10.0.0.6", port: 80, name: "Hub", next))
        #expect(!form.useHTTPS)
    }

    @Test(
        "a scanned HTTPS camera matches the same address saved as port 80",
        arguments: [ControlTransport.https, nil]
    )
    func savedPort80IsDuplicate(saved: ControlTransport?) {
        let existing = [CameraEntry(
            displayName: "Existing", host: "10.0.0.5", port: 80,
            username: "admin", controlTransport: saved
        )]
        var form = draft(host: "")
        form.apply(device("10.0.0.5", port: 443, name: "Argus", .https))
        #expect(errors(form.validate(existing: existing))?[.host] != nil)
    }

    @Test("typed ports 80 and 443 are different cameras")
    func typedPort443IsNotPort80() {
        let existing = [CameraEntry(displayName: "Existing", host: "10.0.0.5", port: 80, username: "admin")]
        let typed = draft(host: "10.0.0.5", port: "443").validate(existing: existing)
        #expect(errors(typed) == nil)
    }

    @Test("typing the saved port of an older HTTPS camera is still a duplicate")
    func typedSavedPortIsDuplicate() {
        let existing = [CameraEntry(
            displayName: "Existing", host: "10.0.0.5", port: 80,
            username: "admin", controlTransport: .https
        )]
        let typed = draft(host: "10.0.0.5", port: "80").validate(existing: existing)
        #expect(errors(typed)?[.host] != nil)
    }
}
