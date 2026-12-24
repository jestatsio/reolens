import Testing
@testable import ReolinkBaichuan

/// Only the part that runs without a microphone: what the camera hears when
/// talk fails on this side. Reaching that point through `start()` needs a real
/// audio engine.
@Suite("Talkback failure after the camera accepts")
struct BaichuanTalkbackTests {
    @Test("The camera gets one reset, also when the button is let go afterward")
    func failureSendsOneReset() async {
        let transport = ScriptedTransport()
        let client = BaichuanClient(
            credentials: BaichuanCredentials(host: "192.0.2.10", username: "admin", password: "x"),
            transport: transport
        )
        let talk = BaichuanTalkbackSession(client: client, channelID: 3)

        await talk.failAfterAccept("no audio engine")
        let state = await talk.currentState()
        #expect(state == .failed("no audio engine"))
        await talk.stop()

        let sent = await transport.sent.map(\.header)
        #expect(sent.map(\.msgID) == [BcMessageID.talkReset])
        #expect(sent.first?.channelID == 3)
    }
}
