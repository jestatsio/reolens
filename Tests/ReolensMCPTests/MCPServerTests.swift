import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ReolensCore
@testable import ReolensMCP

/// In-memory CameraAPI for MCP dispatch tests (mirrors the server tests'
/// fake; duplicated because test targets don't share helpers).
struct FakeAPI: CameraAPI {
    var cams = [CameraResource(id: "CAM-1", displayName: "Front Door", kind: .camera, channelCount: 1, online: true)]
    func cameras() async throws -> [CameraResource] { cams }
    func camera(_ id: CameraID) async throws -> CameraResource {
        guard let cam = cams.first(where: { $0.id == id }) else { throw APIError.cameraNotFound(id) }
        return cam
    }
    var hubChannels: [CameraID: [ChannelResource]] = [:]
    var unreachable: Set<CameraID> = []
    var still: Data?
    func channels(_ id: CameraID) async throws -> [ChannelResource] {
        if unreachable.contains(id) { throw APIError.upstreamUnreachable() }
        if let channels = hubChannels[id] { return channels }
        return [ChannelResource(id: 0, name: "Front Door", online: true, capabilities: ChannelCapabilities(ptz: true, talk: false, ai: [.person]))]
    }
    /// Channels above 0 append their number, so tests can tell which one was used.
    func snapshot(_ id: CameraID, channel: Int) async throws -> ImagePayload {
        ImagePayload(bytes: still ?? Data([0xFF, 0xD8] + (channel == 0 ? [] : [UInt8(channel)])))
    }
    func streamRef(_ id: CameraID, channel: Int, quality: StreamQuality) async throws -> StreamRef { StreamRef(quality: quality, codec: "h264") }
    func ptz(_ id: CameraID, channel: Int, _ command: PTZCommand) async throws {}
    func reboot(_ id: CameraID) async throws {}
    func diagnostics(_ id: CameraID) async throws -> CameraDiagnostics {
        CameraDiagnostics(id: id, connectionStatus: .connected, controlTransport: .https, online: true, channelCount: 1, eventCount: 2, lastError: nil)
    }
    /// Clips by "device/channel"; `recordingError` fails that key instead.
    var clips: [String: [RecordingResource]] = [:]
    var recordingError: [String: APIError] = [:]
    var clipFile: URL?
    func recordings(_ id: CameraID, channel: Int, _ query: RecordingQuery) async throws -> RecordingPage {
        if let error = recordingError["\(id)/\(channel)"] { throw error }
        let all = (clips["\(id)/\(channel)"] ?? []).filter { query.matches(description: $0.description, triggers: $0.triggers) }
        let page = Array(all.prefix(query.limit ?? 200))
        return RecordingPage(items: page, nextCursor: page.count < all.count ? "next" : nil)
    }
    func recordingDownload(_ id: CameraID, channel: Int, _ recording: RecordingID, to destination: URL) async throws {
        guard clips["\(id)/\(channel)"]?.contains(where: { $0.id == recording }) == true else { throw APIError.notFound() }
        if let clipFile { return try FileManager.default.copyItem(at: clipFile, to: destination) }
        try Data("\(id)/\(channel)/\(recording)".utf8).write(to: destination, options: .withoutOverwriting)
    }
    func settings(_ id: CameraID, channel: Int) async throws -> ChannelSettings { ChannelSettings(name: "Front Door", notificationsEnabled: true) }
    func updateSettings(_ id: CameraID, channel: Int, _ patch: ChannelSettingsPatch) async throws -> ChannelSettings {
        ChannelSettings(name: patch.name ?? "Front Door", osd: patch.osd, notificationsEnabled: patch.notificationsEnabled ?? true)
    }
    func events(_ filter: EventFilter) -> AsyncStream<EventResource> { AsyncStream { $0.finish() } }
    func health() async throws -> SystemHealth { SystemHealth(cameraCount: cams.count, onlineCount: 1) }
}

private func parse(_ line: String?) -> JSONValue? {
    line.flatMap { JSONValue.parse($0) }
}

@Suite("MCPServer")
struct MCPServerTests {
    let server = MCPServer(api: FakeAPI())

    @Test("initialize negotiates a supported protocol version")
    func initialize() async {
        let response = parse(await server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#))
        #expect(response?["result"]?["protocolVersion"]?.stringValue == "2025-03-26")
        #expect(response?["result"]?["serverInfo"]?["name"]?.stringValue == "reolens")
    }

    @Test("notifications never get a response; blank lines are ignored")
    func notifications() async {
        #expect(await server.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect(await server.handle(line: "   ") == nil)
    }

    @Test("tools/list exposes the full catalog with schemas")
    func toolsList() async {
        let response = parse(await server.handle(line: #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        let tools = response?["result"]?["tools"]?.arrayValue ?? []
        #expect(tools.count == MCPTools.all.count)
        #expect(tools.contains { $0["name"]?.stringValue == "camera_snapshot" })
        #expect(tools.allSatisfy { $0["inputSchema"] != nil })
    }

    @Test("tools/call cameras_list returns DTO JSON text")
    func callList() async {
        let response = parse(await server.handle(line: #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"cameras_list","arguments":{}}}"#))
        let text = response?["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        #expect(text.contains("Front Door"))
        #expect(response?["result"]?["isError"] == nil)
    }

    @Test("camera selectors accept exact display names")
    func selectorByName() async {
        let response = parse(await server.handle(line: #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"camera_diagnostics","arguments":{"camera":"front door"}}}"#))
        let text = response?["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        #expect(text.contains(#""connectionStatus":"connected""#))
    }

    @Test("unknown camera surfaces the contract error code as an isError result")
    func unknownCamera() async {
        let response = parse(await server.handle(line: #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"camera_get","arguments":{"camera":"nope"}}}"#))
        #expect(response?["result"]?["isError"]?.boolValue == true)
        let text = response?["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        #expect(text.contains("camera_not_found"))
    }

    @Test("snapshot returns MCP image content")
    func snapshot() async {
        let response = parse(await server.handle(line: #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"camera_snapshot","arguments":{"camera":"CAM-1"}}}"#))
        let content = response?["result"]?["content"]?.arrayValue?.first
        #expect(content?["type"]?.stringValue == "image")
        #expect(content?["mimeType"]?.stringValue == "image/jpeg")
        #expect(content?["data"]?.stringValue == Data([0xFF, 0xD8]).base64EncodedString())
    }

    @Test("reboot without confirm is refused before touching the camera")
    func rebootGate() async {
        let response = parse(await server.handle(line: #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"camera_reboot","arguments":{"camera":"CAM-1"}}}"#))
        #expect(response?["result"]?["isError"]?.boolValue == true)
        let text = response?["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        #expect(text.contains("confirmation_required"))
    }

    @Test("malformed JSON is a -32700 parse error; unknown method is -32601")
    func protocolErrors() async {
        let parseError = parse(await server.handle(line: "not json"))
        #expect(parseError?["error"]?["code"]?.intValue == -32700)
        let unknown = parse(await server.handle(line: #"{"jsonrpc":"2.0","id":9,"method":"bogus/method"}"#))
        #expect(unknown?["error"]?["code"]?.intValue == -32601)
    }

    @Test("JSONValue round-trips nested structures")
    func jsonValue() {
        let value: JSONValue = ["a": [1, true, "x"], "b": ["c": 2.5]]
        #expect(JSONValue.parse(value.serialized()) == value)
    }
}

@Suite("MCP camera names")
struct MCPCameraNameTests {
    /// A hub that hasn't connected yet looks like a one-channel camera.
    private static let hub = CameraResource(id: "HUB-1", displayName: "Hub", kind: .camera, channelCount: 1, online: false)
    private static let porch = ChannelResource(id: 4, name: "Porch", online: true)
    private static let garage = ChannelResource(id: 7, name: "Garage", online: true)

    private var api: FakeAPI {
        var api = FakeAPI()
        api.cams.append(Self.hub)
        api.hubChannels["HUB-1"] = [Self.porch, Self.garage]
        return api
    }

    /// The channel photographed, or the error text.
    private func snapshot(_ arguments: String, _ api: FakeAPI) async -> (channel: Int?, error: String?) {
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"camera_snapshot","arguments":"# + arguments + "}}"
        let result = parse(await MCPServer(api: api).handle(line: line))?["result"]
        let content = result?["content"]?.arrayValue?.first
        if result?["isError"]?.boolValue == true { return (nil, content?["text"]?.stringValue ?? "") }
        let bytes = Data(base64Encoded: content?["data"]?.stringValue ?? "") ?? Data()
        return (bytes.count > 2 ? Int(bytes[2]) : 0, nil)
    }

    @Test("a camera on a hub is found by its own name, any case")
    func byName() async {
        #expect(await snapshot(#"{"camera":"Porch"}"#, api).channel == 4)
        #expect(await snapshot(#"{"camera":"garage"}"#, api).channel == 7)
        #expect(await snapshot(#"{"camera":"Porch","channel":4}"#, api).channel == 4)
        #expect(await snapshot(#"{"camera":"Front Door"}"#, api).channel == 0)
    }

    @Test("a name and a channel number that disagree take no picture")
    func mismatch() async {
        let result = await snapshot(#"{"camera":"Porch","channel":7}"#, api)
        #expect(result.channel == nil)
        #expect(result.error?.contains("channel 4") == true)
    }

    @Test("naming only the hub lists its cameras instead of using channel 0")
    func hubOnly() async {
        for selector in ["HUB-1", "Hub"] {
            let result = await snapshot(#"{"camera":"\#(selector)"}"#, api)
            #expect(result.channel == nil)
            #expect(result.error?.contains("Porch (4), Garage (7)") == true)
        }
        #expect(await snapshot(#"{"camera":"HUB-1","channel":7}"#, api).channel == 7)
    }

    @Test("a hub with one camera uses that camera's channel, not 0")
    func hubWithOneCamera() async {
        var api = api
        api.hubChannels["HUB-1"] = [Self.garage]
        #expect(await snapshot(#"{"camera":"HUB-1"}"#, api).channel == 7)
    }

    @Test("a name used twice is refused, with ids to choose from")
    func duplicateNames() async {
        var api = api
        api.hubChannels["HUB-1"] = [Self.porch, ChannelResource(id: 9, name: "Porch", online: true)]
        let result = await snapshot(#"{"camera":"Porch"}"#, api)
        #expect(result.channel == nil)
        #expect(result.error?.contains("HUB-1 channel 4, HUB-1 channel 9") == true)
    }

    @Test("an unknown name says so; an unreachable hub is reported as unreachable")
    func notFound() async {
        #expect(await snapshot(#"{"camera":"Attic"}"#, api).error?.contains("camera_not_found") == true)
        var offline = api
        offline.unreachable = ["HUB-1"]
        #expect(await snapshot(#"{"camera":"Porch"}"#, offline).error?.contains("upstream_unreachable") == true)
        #expect(await snapshot(#"{"camera":"HUB-1"}"#, offline).channel == nil)
    }

    @Test("reboot takes a device, never a camera on a hub")
    func rebootStaysDeviceWide() async {
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"camera_reboot","arguments":{"camera":"Porch","confirm":true}}}"#
        let result = parse(await MCPServer(api: api).handle(line: line))?["result"]
        #expect(result?["isError"]?.boolValue == true)
    }
}

@Suite("MCP snapshot size")
struct MCPSnapshotSizeTests {
    private func jpeg(_ width: Int, _ height: Int) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func returned(_ still: Data, _ arguments: String = #"{"camera":"CAM-1"}"#) async throws -> Data {
        var api = FakeAPI()
        api.still = still
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"camera_snapshot","arguments":"# + arguments + "}}"
        let content = parse(await MCPServer(api: api).handle(line: line))?["result"]?["content"]?.arrayValue?.first
        return try #require(Data(base64Encoded: content?["data"]?.stringValue ?? ""))
    }

    private func size(_ data: Data) throws -> [Int] {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return [image.width, image.height]
    }

    @Test("large snapshots shrink to 1920 on the longest side, keeping their shape")
    func shrinks() async throws {
        #expect(try size(await returned(jpeg(3840, 2160))) == [1920, 1080])
        #expect(try size(await returned(jpeg(1536, 2560))) == [1152, 1920])
    }

    @Test("fullSize, small, and unreadable images come back byte for byte")
    func untouched() async throws {
        let large = try jpeg(3840, 2160)
        #expect(try await returned(large, #"{"camera":"CAM-1","fullSize":true}"#) == large)
        let small = try jpeg(640, 360)
        #expect(try await returned(small) == small)
        let junk = Data([0xFF, 0xD8, 0x01])
        #expect(try await returned(junk) == junk)
    }
}
