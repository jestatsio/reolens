import Foundation
import Testing
import ReolensCore
@testable import ReolensServer

private let jsonDecoder: JSONDecoder = {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
}()

/// Builds a request with a bearer token by default.
private func request(
    _ method: String,
    _ path: String,
    query: [String: String] = [:],
    token: String? = "secret",
    body: Data = Data()
) -> HTTPRequest {
    var headers: [String: String] = [:]
    if let token { headers["authorization"] = "Bearer \(token)" }
    return HTTPRequest(method: method, path: path, query: query, headers: headers, body: body)
}

private func responseOf(_ outcome: APIGateway.Outcome) -> HTTPResponse? {
    if case .response(let response) = outcome { return response }
    return nil
}

@Suite("APIGateway — auth")
struct GatewayAuthTests {
    let gateway = APIGateway(api: FakeCameraAPI.oneCamera, token: "secret")

    @Test("only openapi is public; health requires auth")
    func publicRoutes() async throws {
        let openapi = responseOf(await gateway.handle(request("GET", "/v1/openapi.json", token: nil)))
        #expect(openapi?.status == 200)
        // health is no longer public — no pre-auth fleet enumeration (H4).
        let healthNoToken = responseOf(await gateway.handle(request("GET", "/v1/health", token: nil)))
        #expect(healthNoToken?.status == 401)
        let healthAuthed = responseOf(await gateway.handle(request("GET", "/v1/health")))
        #expect(healthAuthed?.status == 200)
    }

    @Test("a nil configured token locks out protected routes (fail-closed)")
    func nilTokenFailsClosed() async throws {
        let locked = APIGateway(api: FakeCameraAPI.oneCamera, token: nil)
        // Even with a bearer header, no configured token → 401 (C1).
        let response = responseOf(await locked.handle(request("GET", "/v1/cameras", token: "anything")))
        #expect(response?.status == 401)
        // openapi stays reachable (public, carries no camera data).
        let openapi = responseOf(await locked.handle(request("GET", "/v1/openapi.json", token: nil)))
        #expect(openapi?.status == 200)
    }

    @Test("protected route without a token is 401")
    func missingToken() async throws {
        let response = responseOf(await gateway.handle(request("GET", "/v1/cameras", token: nil)))
        #expect(response?.status == 401)
    }

    @Test("protected route with the wrong token is 401")
    func wrongToken() async throws {
        let response = responseOf(await gateway.handle(request("GET", "/v1/cameras", token: "nope")))
        #expect(response?.status == 401)
    }

    @Test("constant-time compare matches only identical tokens")
    func constantTime() {
        #expect(APIGateway.constantTimeEqual("abc123", "abc123"))
        #expect(!APIGateway.constantTimeEqual("abc123", "abc124"))
        #expect(!APIGateway.constantTimeEqual("abc", "abc123"))
    }
}

@Suite("APIGateway — snapshot-only token")
struct GatewaySnapshotTokenTests {
    private static let address = "192.0.2.50"
    private static let hub = CameraResource(
        id: "HUB-1", displayName: address, kind: .hub, model: "Home Hub",
        channelCount: 2, online: true, host: address
    )
    private let gateway = APIGateway(
        api: FakeCameraAPI(cameraList: [hub], channelList: FakeCameraAPI.oneCamera.channelList),
        token: "secret", snapshotToken: "snap"
    )

    @Test("allows health, cameras, one camera, channels, and snapshot", arguments: [
        "/v1/health", "/v1/cameras", "/v1/cameras/HUB-1",
        "/v1/cameras/HUB-1/channels", "/v1/cameras/HUB-1/channels/0/snapshot",
    ])
    func allowed(path: String) async {
        #expect(responseOf(await gateway.handle(request("GET", path, token: "snap")))?.status == 200)
    }

    @Test("refuses everything else with 403, unknown routes included", arguments: [
        ("GET", "/v1/events"),
        ("GET", "/v1/cameras/HUB-1/diagnostics"),
        ("POST", "/v1/cameras/HUB-1/reboot"),
        ("POST", "/v1/cameras/HUB-1/channels/0/ptz"),
        ("GET", "/v1/cameras/HUB-1/channels/0/stream"),
        ("GET", "/v1/cameras/HUB-1/channels/0/mjpeg"),
        ("GET", "/v1/cameras/HUB-1/channels/0/recordings"),
        ("GET", "/v1/cameras/HUB-1/channels/0/recordings/clip.mp4/download"),
        ("GET", "/v1/cameras/HUB-1/channels/0/settings"),
        ("PATCH", "/v1/cameras/HUB-1/channels/0/settings"),
        ("POST", "/v1/cameras/HUB-1/channels/0/snapshot"),
        ("GET", "/v1/some-future-route"),
    ])
    func refused(method: String, path: String) async {
        #expect(responseOf(await gateway.handle(request(method, path, token: "snap")))?.status == 403)
    }

    @Test("with recordings allowed, it can search and download them and still nothing else", arguments: [
        ("GET", "/v1/cameras/HUB-1/channels/0/recordings", 200),
        ("GET", "/v1/cameras/HUB-1/channels/0/recordings/clip.mp4/download", 200),
        ("GET", "/v1/cameras/HUB-1/channels/0/snapshot", 200),
        ("DELETE", "/v1/cameras/HUB-1/channels/0/recordings/clip.mp4/download", 403),
        ("GET", "/v1/cameras/HUB-1/channels/0/recordings/clip.mp4/other", 403),
        ("GET", "/v1/events", 403),
        ("GET", "/v1/cameras/HUB-1/channels/0/settings", 403),
        ("PATCH", "/v1/cameras/HUB-1/channels/0/settings", 403),
        ("GET", "/v1/cameras/HUB-1/channels/0/stream", 403),
        ("POST", "/v1/cameras/HUB-1/channels/0/ptz", 403),
        ("POST", "/v1/cameras/HUB-1/reboot", 403),
    ])
    func recordingsAllowed(method: String, path: String, status: Int) async {
        let gateway = APIGateway(
            api: FakeCameraAPI(cameraList: [Self.hub]),
            token: "secret", snapshotToken: "snap", snapshotTokenReadsRecordings: true
        )
        let query = path.hasSuffix("recordings") ? ["from": "2026-05-30T00:00:00Z", "to": "2026-05-30T01:00:00Z"] : [:]
        #expect(responseOf(await gateway.handle(request(method, path, query: query, token: "snap")))?.status == status)
    }

    @Test("descriptions of clips only with recordings allowed, and never the event stream", arguments: [false, true])
    func descriptions(allowed: Bool) async throws {
        var api = FakeCameraAPI(cameraList: [Self.hub])
        api.recordingItems = [RecordingResource(id: "clip.mp4", start: .distantPast, end: .distantPast, description: "Person standing by a door")]
        let gateway = APIGateway(api: api, token: "secret", snapshotToken: "snap", snapshotTokenReadsRecordings: allowed)
        let window = ["from": "2026-05-30T00:00:00Z", "to": "2026-05-30T01:00:00Z"]
        let clips = try #require(responseOf(await gateway.handle(request("GET", "/v1/cameras/HUB-1/channels/0/recordings", query: window, token: "snap"))))
        #expect(clips.status == (allowed ? 200 : 403))
        #expect(String(decoding: clips.body, as: UTF8.self).contains("Person standing by a door") == allowed)
        #expect(responseOf(await gateway.handle(request("GET", "/v1/events", token: "snap")))?.status == 403)
    }

    @Test("never returns the device address, even when it is the display name", arguments: ["/v1/cameras", "/v1/cameras/HUB-1"])
    func hidesAddress(path: String) async throws {
        let limited = try #require(responseOf(await gateway.handle(request("GET", path, token: "snap"))))
        let text = String(decoding: limited.body, as: UTF8.self)
        #expect(!text.contains(Self.address))
        #expect(text.contains("Home Hub"))
        // The full token still gets it (Home Assistant builds RTSP URLs from it).
        let full = try #require(responseOf(await gateway.handle(request("GET", path))))
        #expect(String(decoding: full.body, as: UTF8.self).contains(Self.address))
    }

    @Test("a channel named after the device address loses its name; others keep theirs")
    func hidesAddressInChannelNames() async throws {
        var fake = FakeCameraAPI(cameraList: [Self.hub])
        fake.channelList = [ChannelResource(id: 0, name: Self.address, online: true), ChannelResource(id: 1, name: "Porch", online: true)]
        let gateway = APIGateway(api: fake, token: "secret", snapshotToken: "snap")
        let response = try #require(responseOf(await gateway.handle(request("GET", "/v1/cameras/HUB-1/channels", token: "snap"))))
        let decoded = try jsonDecoder.decode(APIResponse<[ChannelResource]>.self, from: response.body)
        #expect(decoded.data?.map(\.name) == [nil, "Porch"])
    }

    @Test("a missing full token locks out the snapshot token too (fail-closed)")
    func nilFullToken() async {
        let locked = APIGateway(api: FakeCameraAPI.oneCamera, token: nil, snapshotToken: "snap")
        #expect(responseOf(await locked.handle(request("GET", "/v1/cameras", token: "snap")))?.status == 401)
    }

    @Test("a name that merely contains an address is replaced; ordinary names are kept")
    func redactedNames() {
        func name(_ displayName: String, model: String? = nil, host: String? = "cam.local") -> String {
            CameraResource(id: "C", displayName: displayName, kind: .nvr, model: model, channelCount: 1, online: true, host: host)
                .withoutAddress.displayName
        }
        #expect(name("Hub (198.51.100.9)") == "nvr")          // stale address, not the current host
        #expect(name("CAM.local:80", model: "RLN8") == "RLN8")
        #expect(name("Front Door 5") == "Front Door 5")
        #expect(name("Porch", host: "") == "Porch")
        #expect(name("Front Camera", host: "cam") == "Front Camera")
    }

    @Test("without a configured snapshot token, no second token is accepted")
    func unsetSnapshotToken() async {
        let gateway = APIGateway(api: FakeCameraAPI.oneCamera, token: "secret")
        #expect(responseOf(await gateway.handle(request("GET", "/v1/cameras", token: "snap")))?.status == 401)
        #expect(responseOf(await gateway.handle(request("GET", "/v1/cameras", token: "")))?.status == 401)
    }
}

@Suite("APIGateway — routing")
struct GatewayRoutingTests {
    let gateway = APIGateway(api: FakeCameraAPI.oneCamera, token: "secret")

    @Test("GET /v1/cameras returns the list with a count")
    func listCameras() async throws {
        let response = try #require(responseOf(await gateway.handle(request("GET", "/v1/cameras"))))
        #expect(response.status == 200)
        let decoded = try jsonDecoder.decode(APIResponse<[CameraResource]>.self, from: response.body)
        #expect(decoded.data?.count == 1)
        #expect(decoded.meta?.count == 1)
        #expect(decoded.data?.first?.id == "CAM-1")
    }

    @Test("GET /v1/cameras/{id} maps a not-found to 404 + stable code")
    func unknownCamera() async throws {
        let response = try #require(responseOf(await gateway.handle(request("GET", "/v1/cameras/CAM-X"))))
        #expect(response.status == 404)
        struct E: Decodable { let error: APIError }
        let decoded = try jsonDecoder.decode(E.self, from: response.body)
        #expect(decoded.error.code == "camera_not_found")
    }

    @Test("GET snapshot returns JPEG bytes")
    func snapshot() async throws {
        let response = try #require(responseOf(await gateway.handle(request("GET", "/v1/cameras/CAM-1/channels/0/snapshot"))))
        #expect(response.status == 200)
        #expect(response.headers["Content-Type"] == "image/jpeg")
        #expect(response.body == Data([0xFF, 0xD8, 0xFF]))
    }

    @Test("snapshot of an unreachable camera maps to 502")
    func snapshotUnreachable() async throws {
        var fake = FakeCameraAPI.oneCamera
        fake.unreachableCameraID = "CAM-1"
        let gateway = APIGateway(api: fake, token: "secret")
        let response = try #require(responseOf(await gateway.handle(request("GET", "/v1/cameras/CAM-1/channels/0/snapshot"))))
        #expect(response.status == 502)
    }

    @Test("POST ptz with a valid body is 202; bad body is 400; bad channel is 400")
    func ptz() async throws {
        let good = responseOf(await gateway.handle(
            request("POST", "/v1/cameras/CAM-1/channels/0/ptz", body: Data(#"{"op":"left","speed":32}"#.utf8))
        ))
        #expect(good?.status == 202)

        let badBody = responseOf(await gateway.handle(
            request("POST", "/v1/cameras/CAM-1/channels/0/ptz", body: Data("not json".utf8))
        ))
        #expect(badBody?.status == 400)

        let badChannel = responseOf(await gateway.handle(
            request("POST", "/v1/cameras/CAM-1/channels/x/ptz", body: Data(#"{"op":"left"}"#.utf8))
        ))
        #expect(badChannel?.status == 400)
    }

    /// The camera protocol has one byte for the channel, and the app crashed on a larger number.
    @Test("a channel no camera can have is 400 before anything is asked", arguments: ["-1", "256", "300", "x"])
    func channelOutOfRange(channel: String) async {
        let base = "/v1/cameras/CAM-1/channels/\(channel)"
        for path in ["\(base)/snapshot", "\(base)/recordings/a/download"] {
            #expect(responseOf(await gateway.handle(request("GET", path)))?.status == 400, "\(path)")
        }
    }

    @Test("recordings requires from/to and returns items")
    func recordings() async throws {
        var fake = FakeCameraAPI.oneCamera
        fake.recordingItems = [RecordingResource(
            id: "REC-1",
            start: Date(timeIntervalSince1970: 1_700_000_000),
            end: Date(timeIntervalSince1970: 1_700_000_030),
            triggers: [.person]
        )]
        let gateway = APIGateway(api: fake, token: "secret")

        let missing = responseOf(await gateway.handle(request("GET", "/v1/cameras/CAM-1/channels/0/recordings")))
        #expect(missing?.status == 400)

        let ok = try #require(responseOf(await gateway.handle(request(
            "GET", "/v1/cameras/CAM-1/channels/0/recordings",
            query: ["from": "2026-05-30T00:00:00Z", "to": "2026-05-30T23:59:59Z"]
        ))))
        #expect(ok.status == 200)
        let decoded = try jsonDecoder.decode(APIResponse<[RecordingResource]>.self, from: ok.body)
        #expect(decoded.data?.first?.id == "REC-1")

        for (text, count) in [("person", 1), ("truck", 0)] {
            let page = try #require(responseOf(await gateway.handle(request(
                "GET", "/v1/cameras/CAM-1/channels/0/recordings",
                query: ["from": "2026-05-30T00:00:00Z", "to": "2026-05-30T23:59:59Z", "text": text]
            ))))
            #expect(try jsonDecoder.decode(APIResponse<[RecordingResource]>.self, from: page.body).data?.count == count)
        }
    }

    @Test("a text of more than 200 characters is refused, and the error doesn't repeat it", arguments: [
        (String(repeating: "x", count: 200), 200), (String(repeating: "x", count: 201), 400),
        // One letter with 200 accents looks like a single character.
        ("e" + String(repeating: "\u{301}", count: 200), 400),
    ])
    func longText(text: String, status: Int) async throws {
        let response = try #require(responseOf(await gateway.handle(request(
            "GET", "/v1/cameras/CAM-1/channels/0/recordings",
            query: ["from": "2026-05-30T00:00:00Z", "to": "2026-05-30T23:59:59Z", "text": text]
        ))))
        #expect(response.status == status)
        #expect(!String(decoding: response.body, as: UTF8.self).contains(text))
    }

    @Test("settings GET and PATCH round-trip the patch")
    func settings() async throws {
        let get = responseOf(await gateway.handle(request("GET", "/v1/cameras/CAM-1/channels/0/settings")))
        #expect(get?.status == 200)

        let patched = try #require(responseOf(await gateway.handle(request(
            "PATCH", "/v1/cameras/CAM-1/channels/0/settings",
            body: Data(#"{"name":"Renamed"}"#.utf8)
        ))))
        #expect(patched.status == 200)
        let decoded = try jsonDecoder.decode(APIResponse<ChannelSettings>.self, from: patched.body)
        #expect(decoded.data?.name == "Renamed")
    }

    @Test("unknown path is 404")
    func unknownPath() async throws {
        let response = responseOf(await gateway.handle(request("GET", "/v1/nonsense")))
        #expect(response?.status == 404)
    }

    @Test("GET diagnostics returns the camera's session snapshot")
    func diagnostics() async throws {
        let response = try #require(responseOf(await gateway.handle(request("GET", "/v1/cameras/CAM-1/diagnostics"))))
        #expect(response.status == 200)
        let decoded = try jsonDecoder.decode(APIResponse<CameraDiagnostics>.self, from: response.body)
        #expect(decoded.data?.id == "CAM-1")
        #expect(decoded.data?.controlTransport == .baichuan)
        #expect(decoded.data?.connectionStatus == .connected)
    }

    @Test("diagnostics for an unknown camera is 404")
    func diagnosticsUnknown() async throws {
        let response = try #require(responseOf(await gateway.handle(request("GET", "/v1/cameras/CAM-X/diagnostics"))))
        #expect(response.status == 404)
    }

    @Test("POST reboot is 202; GET reboot is 404 (wrong method)")
    func reboot() async throws {
        let ok = responseOf(await gateway.handle(request("POST", "/v1/cameras/CAM-1/reboot")))
        #expect(ok?.status == 202)
        // Wrong method falls through to not-found rather than rebooting.
        let wrongMethod = responseOf(await gateway.handle(request("GET", "/v1/cameras/CAM-1/reboot")))
        #expect(wrongMethod?.status == 404)
    }

    @Test("reboot for an unknown camera is 404")
    func rebootUnknown() async throws {
        let response = try #require(responseOf(await gateway.handle(request("POST", "/v1/cameras/CAM-X/reboot"))))
        #expect(response.status == 404)
    }

    @Test("recording download returns the clip for that camera and channel, and leaves no file behind")
    func downloadBytes() async throws {
        let response = try #require(responseOf(await gateway.handle(
            request("GET", "/v1/cameras/CAM-1/channels/3/recordings/%2Fmnt%2Fclip%201.mp4/download")
        )))
        #expect(response.status == 200)
        #expect(response.headers["Content-Type"] == "video/mp4")
        let parts = String(decoding: response.body, as: UTF8.self).split(separator: "|").map(String.init)
        #expect(parts.prefix(4) == ["clip", "CAM-1", "3", "/mnt/clip 1.mp4"])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(try #require(parts.last))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("a download with a bad channel is 400; a camera failure passes through")
    func downloadErrors() async {
        #expect(responseOf(await gateway.handle(request("GET", "/v1/cameras/CAM-1/channels/x/recordings/a/download")))?.status == 400)
        var fake = FakeCameraAPI.oneCamera
        fake.unreachableCameraID = "CAM-1"
        let failing = APIGateway(api: fake, token: "secret")
        #expect(responseOf(await failing.handle(request("GET", "/v1/cameras/CAM-1/channels/0/recordings/a/download")))?.status == 502)
    }

    @Test("events returns a stream, filtered by query")
    func events() async throws {
        var fake = FakeCameraAPI.oneCamera
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        fake.emittedEvents = [
            EventResource(id: "E1", cameraID: "CAM-1", channel: 0, kind: .ai, detection: .person, timestamp: t),
            EventResource(id: "E2", cameraID: "CAM-2", channel: 0, kind: .ai, detection: .vehicle, timestamp: t),
        ]
        let gateway = APIGateway(api: fake, token: "secret")

        let outcome = await gateway.handle(request("GET", "/v1/events", query: ["cameraId": "CAM-1"]))
        guard case .events(let stream) = outcome else {
            Issue.record("expected an events stream")
            return
        }
        var received: [EventResource] = []
        for await event in stream { received.append(event) }
        #expect(received.map(\.id) == ["E1"])
    }

    @Test("mjpeg returns a live JPEG frame stream")
    func mjpeg() async throws {
        let outcome = await gateway.handle(request("GET", "/v1/cameras/CAM-1/channels/0/mjpeg"))
        guard case .mjpeg(let stream) = outcome else {
            Issue.record("expected an mjpeg stream")
            return
        }
        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        #expect(first == Data([0xFF, 0xD8, 0xFF]))   // FakeCameraAPI.snapshotBytes
        // Dropping the stream here cancels the poll loop (onTermination).
    }

    @Test("a reader that falls behind gets the newest picture, then the end when the camera goes", .timeLimit(.minutes(1)))
    func mjpegKeepsOnlyNewest() async throws {
        let (sixthCall, reached) = AsyncStream.makeStream(of: Void.self)
        let calls = Counter()
        var api = FakeCameraAPI.oneCamera
        api.snapshotHandler = {
            let call = await calls.next()
            guard call <= 5 else {
                reached.finish()
                throw APIError.upstreamUnreachable()   // the camera went away
            }
            return Data([UInt8(call)])
        }
        let stream = try await mjpegStream(of: api)
        for await _ in sixthCall {}   // all five are in, none read
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() == Data([5]))
        #expect(await iterator.next() == nil)
    }

    @Test("dropping the reader stops asking the camera", .timeLimit(.minutes(1)))
    func mjpegStopsWithoutReader() async throws {
        let (cancelled, report) = AsyncStream.makeStream(of: Bool.self)
        let (asking, ask) = AsyncStream.makeStream(of: Void.self)
        let calls = Counter()
        var api = FakeCameraAPI.oneCamera
        api.snapshotHandler = {
            if await calls.next() > 1 {
                // Held here until the poll loop is cancelled.
                ask.finish()
                do { try await Task.sleep(for: .seconds(30)) } catch {
                    report.yield(true)
                    throw error
                }
                report.yield(false)
            }
            return Data([1])
        }
        do {
            var iterator = try await mjpegStream(of: api).makeAsyncIterator()
            #expect(await iterator.next() == Data([1]))
            for await _ in asking {}
        }
        #expect(await cancelled.first { _ in true } == true)
    }

    private func mjpegStream(of api: FakeCameraAPI) async throws -> AsyncStream<Data> {
        let gateway = APIGateway(api: api, token: "secret")
        let outcome = await gateway.handle(request("GET", "/v1/cameras/CAM-1/channels/0/mjpeg"))
        guard case .mjpeg(let stream) = outcome else { throw APIError.badRequest("expected an mjpeg stream") }
        return stream
    }
}

private actor Counter {
    private var count = 0
    func next() -> Int {
        count += 1
        return count
    }
}

@Suite("APIGateway — query decoding")
struct GatewayQueryTests {
    @Test("recordingQuery parses dates, types, limit")
    func recordingQuery() throws {
        let query = try #require(APIGateway.recordingQuery(from: [
            "from": "2026-05-30T00:00:00Z",
            "to": "2026-05-30T12:00:00Z",
            "types": "person,vehicle",
            "limit": "25",
        ]))
        #expect(query.types == [.person, .vehicle])
        #expect(query.limit == 25)
        #expect(APIGateway.recordingQuery(from: ["from": "2026-05-30T00:00:00Z"]) == nil)
    }

    @Test("eventFilter parses camera/channel/detections")
    func eventFilter() {
        let filter = APIGateway.eventFilter(from: ["cameraId": "CAM-1", "channel": "2", "detections": "person"])
        #expect(filter.cameraID == "CAM-1")
        #expect(filter.channel == 2)
        #expect(filter.detections == [.person])
    }
}
