import Foundation
import Testing
@testable import AppShared

@Suite("Links from widgets") struct CameraLinkTests {
    static let id = "6F9619FF-8B86-D011-B42D-00C04FC964FF"

    @Test("a link opens its camera and channel") func opens() {
        let link = AppIntentFocus.Target.link(cameraID: UUID(uuidString: Self.id)!, channel: 3)
        #expect(link.absoluteString == "reolens://camera/\(Self.id)/3")
        #expect(AppIntentFocus.Target(link: link) == .liveChannel(deviceID: UUID(uuidString: Self.id)!, channelID: 3))
    }

    @Test("anything else opens nothing", arguments: [
        "https://camera/\(id)/0", "reolens://other/\(id)/0", "reolens://camera/not-an-id/0",
        "reolens://camera/\(id)/-1", "reolens://camera/\(id)", "reolens://camera",
        "reolens://camera/\(id)/0/1", "reolens://camera/\(id)/0?at=1", "reolens://camera/\(id)/0#1",
        "reolens://me@camera/\(id)/0", "reolens://camera:80/\(id)/0", "reolens://camera/\(id)/+1",
        "reolens://camera/\(id)/99999999999999999999", "reolens:camera/\(id)/0", "camera/\(id)/0",
    ]) func refused(link: String) throws { #expect(AppIntentFocus.Target(link: try #require(URL(string: link))) == nil) }
}
