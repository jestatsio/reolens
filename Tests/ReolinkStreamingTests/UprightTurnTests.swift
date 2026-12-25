import CoreGraphics
import ReolinkAPI
import Testing
@testable import ReolinkStreaming

@Suite("Upright video")
struct UprightTurnTests {
    @Test("a portrait frame turns upright, main and sub in opposite directions", arguments: [
        (CGSize(width: 1080, height: 1920), StreamKind.main, 270),
        (CGSize(width: 1080, height: 1920), .sub, 90),
        (CGSize(width: 1920, height: 1080), .main, 0),
        (CGSize(width: 1920, height: 1080), .sub, 0),
        (.zero, .main, 0),
    ])
    func turn(frame: CGSize, stream: StreamKind, expected: Int) {
        #expect(stream.uprightTurn(for: frame) == expected)
    }

    @Test("a player that falls back from main knows which stream it plays")
    func streamOfAddress() {
        let urls = StreamURLs(credentials: .init(host: "127.0.0.1", username: "admin", password: "x_sub"))
            .candidatesForLive(channel: 0, stream: .main)
        #expect(urls.map(StreamKind.init(address:)) == [.main, .main, .ext, .ext, .sub, .sub])
    }
}
