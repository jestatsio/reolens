import Testing
import Foundation
@testable import ReolinkAPI

@Suite("Stream URL building")
struct StreamURLTests {

    let creds = CameraCredentials(host: "192.168.1.100", port: 80, username: "admin", password: "p@ss/word")

    @Test func builds_rtsp_h264_main_channel0() {
        let urls = StreamURLs(credentials: creds)
        let url = urls.rtsp(channel: 0, stream: .main, codec: .h264)
        #expect(url.absoluteString.hasPrefix("rtsp://"))
        #expect(url.absoluteString.contains("@192.168.1.100:554/h264Preview_01_main"))
    }

    @Test func builds_rtsp_h265_sub_channel15() {
        let urls = StreamURLs(credentials: creds)
        let url = urls.rtsp(channel: 15, stream: .sub, codec: .h265)
        #expect(url.absoluteString.contains("/h265Preview_16_sub"))
    }

    @Test func live_candidates_default_to_h264_first() {
        let urls = StreamURLs(credentials: creds).candidatesForLive(channel: 0, stream: .main)
        #expect(urls.first?.absoluteString.contains("/h264Preview_01_main") == true)
    }

    @Test func live_candidates_can_prefer_h265_first() {
        let urls = StreamURLs(credentials: creds).candidatesForLive(channel: 0, stream: .main, preferredCodec: .h265)
        #expect(urls.first?.absoluteString.contains("/h265Preview_01_main") == true)
        #expect(urls.dropFirst().first?.absoluteString.contains("/h264Preview_01_main") == true)
    }

    @Test func snapshot_url_uses_token_when_provided() {
        let urls = StreamURLs(credentials: creds)
        let url = urls.snapshot(channel: 0, token: "abc123")
        #expect(url.absoluteString.contains("cmd=Snap"))
        #expect(url.absoluteString.contains("channel=0"))
        #expect(url.absoluteString.contains("token=abc123"))
        #expect(!url.absoluteString.contains("password="))
    }

    @Test func recording_url_holds_the_token_and_no_password() {
        let url = StreamURLs(credentials: creds).recordingDownload(source: "Mp4Record/a.mp4", token: "abc123")
        #expect(url.absoluteString.contains("token=abc123"))
        #expect(!url.absoluteString.contains("admin") && !url.absoluteString.contains("password="))
    }

    @Test func token_expiry_logic() {
        let token = Token(name: "x", issuedAt: Date(), leaseTime: 100)
        #expect(!token.isExpiring(within: 30))
        #expect(token.isExpiring(within: 200))
    }

    @Test func cgi_url_format() {
        let url = creds.cgiURL
        #expect(url.absoluteString == "http://192.168.1.100/cgi-bin/api.cgi")
    }

    @Test func cgi_url_https_default_port() {
        let httpsCreds = CameraCredentials(host: "192.168.1.100", port: 443, username: "u", password: "p", useHTTPS: true)
        #expect(httpsCreds.baseURL.absoluteString == "https://192.168.1.100")
    }

    @Test("An address saved by an older version, with a port in it, still works", arguments: [
        ("192.168.1.9:8080", 80, "http://192.168.1.9:8080", "@192.168.1.9:554/", "192.168.1.9"),
        ("192.168.1.9:8080", 8000, "http://192.168.1.9:8000", "@192.168.1.9:554/", "192.168.1.9"),
        ("192.168.1.9/", 80, "http://192.168.1.9", "@192.168.1.9:554/", "192.168.1.9"),
        ("fe80::1", 8000, "http://[fe80::1]:8000", "@[fe80::1]:554/", "fe80::1"),
        ("[fe80::1]", 80, "http://[fe80::1]", "@[fe80::1]:554/", "fe80::1"),
        ("[fe80::1]:8080", 80, "http://[fe80::1]:8080", "@[fe80::1]:554/", "fe80::1"),
    ])
    func address_with_a_port(host: String, port: Int, base: String, stream: String, name: String) {
        let creds = CameraCredentials(host: host, port: port, username: "admin", password: "secret")
        #expect(creds.baseURL.absoluteString == base)
        #expect(StreamURLs(credentials: creds).rtsp().absoluteString.contains(stream))
        #expect(creds.hostName == name)
    }

    @Test("An address that no URL can hold doesn't end the app", arguments: ["", "[", "]", "[fe80", ":::", "a b", "%", "10.0.0.5:x"])
    func impossible_address(host: String) {
        for https in [false, true] {
            let creds = CameraCredentials(host: host, port: 8000, username: "admin", password: "secret", useHTTPS: https)
            let urls = StreamURLs(credentials: creds)
            _ = (creds.cgiURL, urls.candidatesForLive(), urls.snapshot(token: "a"), urls.recordingDownload(source: "a", token: "a"))
        }
    }
}
