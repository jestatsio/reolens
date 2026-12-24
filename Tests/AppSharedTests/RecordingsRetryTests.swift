import Testing
import Foundation
@testable import ReolinkAPI

/// 0.5.0 — `RecordingsView.reload()` was stranding with "Empty response
/// from camera" whenever the camera dropped the login, because the raw path
/// didn't log in again. These tests pin how it reads the camera's answer.
@Suite("CGIClient dropped-login detection")
struct CGIClientLoginRequiredDetectionTests {
    private let client = CGIClient(credentials: CameraCredentials(host: "192.0.2.30", username: "u", password: "p"))

    @Test("A dropped login, as cameras write it", arguments: [
        // Posted by a camera owner, with a space before each colon.
        #"[ { "cmd" : "Search", "code" : 1, "error" : { "detail" : "please login first", "rspCode" : -6 } } ]"#,
        #"[{"cmd":"Search","code":1,"error":{"detail":"please login first","rspCode":-6}}]"#,
        // A Home Hub Pro on firmware v3.0.0.x.
        #"[{"cmd":"Search","code":1,"error":{"rspCode":-10}}]"#,
        #"[{"cmd":"Search","code":1,"error":{"rspCode": -10}}]"#,
        // Some firmware sends the object without the array.
        #"{"cmd":"Search","code":1,"error":{"rspCode":-21,"detail":"token error"}}"#,
    ])
    func dropped(reply: String) async {
        #expect(await client.responseSignalsLoginRequired(Data(reply.utf8)))
    }

    @Test("Everything else", arguments: [
        #"[{"cmd":"Search","code":0,"value":{"SearchResult":{"channel":0}}}]"#,
        #"[{"cmd":"Search","code":1,"error":{"rspCode":-17}}]"#,
        #"[{"cmd":"Search","code":1,"error":{"rspCode":-10,"detail":"protocol error"}}]"#,
        #"[{"cmd":"Search","code":1,"error":{"rspCode":-100}}]"#,
        #"[{"cmd":"Search","code":1,"error":{"rspCode":-105}}]"#,
        #"<html>"rspCode":-10</html>"#,
        "",
    ])
    func other(reply: String) async {
        #expect(await !client.responseSignalsLoginRequired(Data(reply.utf8)))
    }

    @Test("Bytes that aren't text")
    func handlesGarbage() async {
        #expect(await !client.responseSignalsLoginRequired(Data([0xFF, 0xFE, 0x00, 0xC0])))
    }
}
