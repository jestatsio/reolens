import AVFoundation
import ImageIO
import Testing
import ReolensCore
@testable import ReolensMCP

@Suite("MCP recordings")
struct RecordingToolTests {
    private static func clip(_ id: String, at seconds: Double) -> RecordingResource {
        RecordingResource(id: id, start: Date(timeIntervalSince1970: seconds), end: Date(timeIntervalSince1970: seconds + 10), triggers: [.person])
    }

    /// One camera plus a hub with two.
    private static var api: FakeAPI {
        var api = FakeAPI()
        api.cams.append(CameraResource(id: "HUB-1", displayName: "Hub", kind: .camera, channelCount: 1, online: false))
        api.hubChannels["HUB-1"] = [ChannelResource(id: 4, name: "Porch", online: true), ChannelResource(id: 7, name: "Garage", online: true)]
        api.clips = ["CAM-1/0": [clip("f", at: 200)], "HUB-1/4": [clip("p2", at: 300), clip("p1", at: 100)], "HUB-1/7": [clip("g", at: 250)]]
        return api
    }

    private func call(_ api: FakeAPI, _ tool: String, _ arguments: JSONValue, folder: URL = URL(fileURLWithPath: "/nonexistent")) async throws -> (content: [JSONValue], isError: Bool) {
        let line = JSONValue.object([
            "jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": .string(tool), "arguments": arguments],
        ]).serialized()
        let response = try #require(await MCPServer(api: api, clipsFolder: folder).handle(line: line))
        let result = try #require(JSONValue.parse(response)?["result"])
        return (result["content"]?.arrayValue ?? [], result["isError"]?.boolValue == true)
    }

    private func search(_ api: FakeAPI, limit: Int = 100) async throws -> (result: JSONValue, isError: Bool) {
        let window: JSONValue = ["from": "1970-01-01T00:00:00Z", "to": "1970-01-01T01:00:00Z", "limit": .int(limit)]
        let (content, isError) = try await call(api, "recordings_search", window)
        return (try #require(content.first?["text"]?.stringValue.flatMap { JSONValue.parse($0) }), isError)
    }

    private func names(_ result: JSONValue) -> [String] {
        (result["recordings"]?.arrayValue ?? []).map { "\($0["camera"]?.stringValue ?? "?") \($0["recording"]?["id"]?.stringValue ?? "?")" }
    }

    @Test("search covers every camera, newest first, each under its own name")
    func searchAll() async throws {
        let (result, _) = try await search(Self.api)
        #expect(names(result) == ["Porch p2", "Garage g", "Front Door f", "Porch p1"])
        #expect(result["recordings"]?.arrayValue?.first?["channel"]?.intValue == 4)
        #expect(result["more"]?.boolValue == false)
        #expect(result["notSearched"]?.arrayValue?.isEmpty == true)
    }

    @Test("search by text finds a description and returns it")
    func searchText() async throws {
        var api = Self.api
        api.clips["HUB-1/4"]?[0].description = "Person standing by a door"
        let window: JSONValue = ["from": "1970-01-01T00:00:00Z", "to": "1970-01-01T01:00:00Z", "text": "door"]
        let (content, _) = try await call(api, "recordings_search", window)
        let result = try #require(content.first?["text"]?.stringValue.flatMap { JSONValue.parse($0) })
        #expect(names(result) == ["Porch p2"])
        #expect(result["recordings"]?.arrayValue?.first?["recording"]?["description"]?.stringValue == "Person standing by a door")
    }

    @Test("text still counts on the next page")
    func textWithCursor() async throws {
        let window: JSONValue = ["camera": "Porch", "from": "1970-01-01T00:00:00Z", "to": "1970-01-01T01:00:00Z", "cursor": "next", "text": "door"]
        let (content, isError) = try await call(Self.api, "camera_recordings", window)
        #expect(!isError)
        let page = try #require(content.first?["text"]?.stringValue.flatMap { JSONValue.parse($0) })
        #expect(page["items"]?.arrayValue?.isEmpty == true)
    }

    @Test("a text that isn't a string is an error, not a search for everything", arguments: ["camera_recordings", "recordings_search"])
    func textOfAnotherType(tool: String) async throws {
        for (text, isRefused) in [(["vehicle"], true), (42, true), (.null, false)] as [(JSONValue, Bool)] {
            let window: JSONValue = ["camera": "Porch", "from": "1970-01-01T00:00:00Z", "to": "1970-01-01T01:00:00Z", "text": text]
            #expect(try await call(Self.api, tool, window).isError == isRefused)
        }
    }

    @Test("both recording tools offer text, and the search says who wrote the descriptions")
    func textInCatalog() throws {
        for name in ["camera_recordings", "recordings_search"] {
            let text = try #require(MCPTools.tool(named: name)?.inputSchema["properties"]?["text"])
            #expect(text["description"]?.stringValue == "Words to find in the description or trigger names.")
        }
        #expect(MCPTools.tool(named: "recordings_search")?.description.contains("Descriptions are written by AI and can be wrong.") == true)
        #expect(MCPTools.tool(named: "recordings_search")?.description.contains("more means older matches may exist: page through each camera with camera_recordings.") == true)
    }

    @Test("search says when it left something out", arguments: [1, 3])
    func searchLimit(limit: Int) async throws {
        let (result, _) = try await search(Self.api, limit: limit)
        #expect(names(result).count == limit)
        #expect(names(result).first == "Porch p2")
        #expect(result["more"]?.boolValue == true)
    }

    @Test("a camera that can't be searched is named, and the rest still answer")
    func searchPartial() async throws {
        var api = Self.api
        api.recordingError["HUB-1/7"] = .upstreamUnreachable()
        api.cams.append(CameraResource(id: "OFF-1", displayName: "Shed", kind: .camera, channelCount: 1, online: false))
        api.unreachable = ["OFF-1"]
        let (result, isError) = try await search(api)
        #expect(!isError)
        #expect(names(result) == ["Porch p2", "Front Door f", "Porch p1"])
        #expect(result["notSearched"]?.arrayValue?.compactMap(\.stringValue) == ["Garage", "Shed"])
    }

    @Test("a token without recordings is an error, not an empty result")
    func searchForbidden() async throws {
        var api = Self.api
        api.recordingError["CAM-1/0"] = .forbidden()
        let (content, isError) = try await search(api)
        #expect(isError)
        #expect(content["code"]?.stringValue == "forbidden")
    }

    @Test("download saves under the camera's name and never replaces a file")
    func save() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        for expected in ["Porch p1.mp4", "Porch p1 2.mp4"] {
            let (content, isError) = try await call(Self.api, "camera_recording_download", ["camera": "Porch", "recording": "p1"], folder: folder)
            #expect(!isError)
            let path = content.first?["text"]?.stringValue.flatMap { JSONValue.parse($0) }?["file"]?.stringValue
            #expect(path == folder.appendingPathComponent(expected).path)
            #expect(try String(contentsOfFile: path ?? "", encoding: .utf8) == "HUB-1/4/p1")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
    }

    @Test("naming one camera with another camera's clip is refused", arguments: ["camera_recording_download", "camera_recording_frames"])
    func wrongCamera(tool: String) async throws {
        let (content, isError) = try await call(Self.api, tool, ["camera": "Porch", "recording": "g"])
        #expect(isError)
        #expect(content.count == 1)
    }

    @Test("frames are different moments in order, each labeled and small enough")
    func frames() async throws {
        var api = Self.api
        let file = try await Self.brighteningClip()
        defer { try? FileManager.default.removeItem(at: file) }
        api.clipFile = file
        let (content, isError) = try await call(api, "camera_recording_frames", ["camera": "Porch", "recording": "p1", "count": 4])
        #expect(!isError)
        #expect(content.compactMap { $0["text"]?.stringValue } == [0.2, 0.8, 1.2, 1.8].map { "\($0) s into a 2.0 s clip" })
        let brightness = try content.compactMap { $0["data"]?.stringValue }.map { try Self.brightness(#require(Data(base64Encoded: $0))) }
        #expect(brightness.count == 4)
        #expect(brightness == brightness.sorted() && Set(brightness).count == 4)
    }

    @Test("a frame count outside 1 to 8 is refused", arguments: [0, 9])
    func frameCount(count: Int) async throws {
        #expect(try await call(Self.api, "camera_recording_frames", ["camera": "Porch", "recording": "p1", "count": .int(count)]).isError)
    }

    @Test("a clip that isn't a video is an error")
    func unreadable() async throws {
        #expect(try await call(Self.api, "camera_recording_frames", ["camera": "Porch", "recording": "p1"]).isError)
    }

    /// Two seconds, 20 frames, getting brighter, with a single keyframe.
    private static func brighteningClip() async throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1920, AVVideoHeightKey: 1080,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 100],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for index in 0..<20 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels), Int32(20 + index * 10), CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 10))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 20, timescale: 10))
        await writer.finishWriting()
        return file
    }

    /// The top-left pixel's red value; also checks the size limit.
    private static func brightness(_ jpeg: Data) throws -> UInt8 {
        let image = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        #expect(max(image.width, image.height) == framePixels)
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel[0]
    }
}
