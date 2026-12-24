import Foundation
import Testing
import ReolensCore
import ReolensClient
@testable import ReolensCLIKit

final class FakeAPI: CameraAPI, @unchecked Sendable {
    var cams = [CameraResource(id: "CAM-1", displayName: "Front Door", kind: .camera, channelCount: 1, online: true)]
    var failure: (any Error)?
    private let lock = NSLock()
    private(set) var ptzOps: [PTZOp] = []
    var eventList: [EventResource] = []

    private func gate() throws { if let failure { throw failure } }
    func cameras() async throws -> [CameraResource] { try gate(); return cams }
    func camera(_ id: CameraID) async throws -> CameraResource {
        try gate()
        guard let cam = cams.first(where: { $0.id == id }) else { throw APIError.cameraNotFound(id) }
        return cam
    }
    var hubChannels: [CameraID: [ChannelResource]] = [:]
    func channels(_ id: CameraID) async throws -> [ChannelResource] { try gate(); return hubChannels[id] ?? [ChannelResource(id: 0, online: true)] }
    func snapshot(_ id: CameraID, channel: Int) async throws -> ImagePayload { try gate(); return ImagePayload(bytes: Data([1, 2, 3])) }
    func streamRef(_ id: CameraID, channel: Int, quality: StreamQuality) async throws -> StreamRef { try gate(); return StreamRef(quality: quality) }
    func ptz(_ id: CameraID, channel: Int, _ command: PTZCommand) async throws {
        try gate()
        lock.withLock { ptzOps.append(command.op) }
    }
    func reboot(_ id: CameraID) async throws { try gate() }
    func diagnostics(_ id: CameraID) async throws -> CameraDiagnostics {
        try gate()
        return CameraDiagnostics(id: id, connectionStatus: .connected, controlTransport: .http, online: true, channelCount: 1, eventCount: 0, lastError: nil)
    }
    func recordings(_ id: CameraID, channel: Int, _ query: RecordingQuery) async throws -> RecordingPage { try gate(); return RecordingPage(items: []) }
    func recordingDownload(_ id: CameraID, channel: Int, _ recording: RecordingID, to destination: URL) async throws {
        try gate()
        try Data("\(id)/\(channel)/\(recording)".utf8).write(to: destination, options: .withoutOverwriting)
    }
    func settings(_ id: CameraID, channel: Int) async throws -> ChannelSettings { try gate(); return ChannelSettings() }
    func updateSettings(_ id: CameraID, channel: Int, _ patch: ChannelSettingsPatch) async throws -> ChannelSettings { try gate(); return ChannelSettings(name: patch.name) }
    func events(_ filter: EventFilter) -> AsyncStream<EventResource> {
        let list = eventList
        return AsyncStream { continuation in
            for event in list where filter.matches(event) { continuation.yield(event) }
            continuation.finish()
        }
    }
    func health() async throws -> SystemHealth { try gate(); return SystemHealth(cameraCount: cams.count, onlineCount: 1) }
}

@Suite("CLIParse")
struct CLIParseTests {
    private func parse(_ argv: [String], env: [String: String] = [:]) -> CLIParse {
        CLIParse.parse(argv: argv, env: env, now: Date(timeIntervalSince1970: 1_000_000))
    }

    @Test("empty and --help show help")
    func help() {
        #expect(parse([]) == .help)
        #expect(parse(["--help"]) == .help)
        #expect(parse(["cameras", "list", "--help"]) == .help)
    }

    @Test("environment supplies URL and token; flags win")
    func envConfig() {
        guard case .run(let config, .camerasList) = parse(["cameras", "list"], env: ["REOLENS_API_URL": "http://mac.local:9000", "REOLENS_API_TOKEN": "sekrit"]) else {
            Issue.record("expected cameras list run"); return
        }
        #expect(config.baseURL.absoluteString == "http://mac.local:9000")
        #expect(config.token == "sekrit")
        guard case .run(let flagged, _) = parse(["--token", "flag-token", "health"], env: ["REOLENS_API_TOKEN": "env-token"]) else {
            Issue.record("expected health run"); return
        }
        #expect(flagged.token == "flag-token")
    }

    @Test("camera commands require --camera; flags may follow the command")
    func cameraRequired() {
        guard case .failure = parse(["snapshot", "--file", "/tmp/x.jpg"]) else {
            Issue.record("expected failure without --camera"); return
        }
        guard case .run(let config, .snapshot(let file)) = parse(["snapshot", "--camera", "Porch", "--file=/tmp/x.jpg"]) else {
            Issue.record("expected snapshot run"); return
        }
        #expect(config.camera == "Porch")
        #expect(file == "/tmp/x.jpg")
    }

    @Test("reboot needs --yes")
    func rebootGate() {
        guard case .failure(let message) = parse(["--camera", "CAM-1", "reboot"]) else {
            Issue.record("expected failure"); return
        }
        #expect(message.contains("--yes"))
        guard case .run(_, .reboot) = parse(["--camera", "CAM-1", "reboot", "--yes"]) else {
            Issue.record("expected reboot run"); return
        }
    }

    @Test("ptz validates op and preset")
    func ptzParse() {
        guard case .failure = parse(["--camera", "C", "ptz", "sideways"]) else { Issue.record("bad op should fail"); return }
        guard case .failure = parse(["--camera", "C", "ptz", "toPreset"]) else { Issue.record("toPreset needs --preset"); return }
        guard case .run(_, .ptz(let command, let duration)) = parse(["--camera", "C", "ptz", "left", "--speed", "8", "--duration-ms", "500"]) else {
            Issue.record("expected ptz run"); return
        }
        #expect(command.op == .left)
        #expect(command.speed == 8)
        #expect(duration == 500)
    }

    @Test("recordings --since resolves against the injected now")
    func recordingsSince() {
        guard case .run(_, .recordingsList(let query)) = parse(["--camera", "C", "recordings", "list", "--since", "24h", "--types", "person,vehicle", "--text", "red truck"]) else {
            Issue.record("expected recordings run"); return
        }
        #expect(query.to == Date(timeIntervalSince1970: 1_000_000))
        #expect(query.from == Date(timeIntervalSince1970: 1_000_000 - 86400))
        #expect(query.types == [.person, .vehicle])
        #expect(query.text == "red truck")
    }

    @Test("settings set requires a field; mcp-server and bad output parse distinctly")
    func miscParse() {
        guard case .failure = parse(["--camera", "C", "settings", "set"]) else { Issue.record("empty set should fail"); return }
        guard case .run(_, .settingsSet(let patch)) = parse(["--camera", "C", "settings", "set", "--osd-name", "off", "--notifications", "on"]) else {
            Issue.record("expected settings run"); return
        }
        #expect(patch.osd?.showName == false)
        #expect(patch.notificationsEnabled == true)
        guard case .mcpServer = parse(["mcp-server"]) else { Issue.record("expected mcpServer"); return }
        guard case .failure = parse(["--output", "yaml", "health"]) else { Issue.record("bad output should fail"); return }
        guard case .failure = parse(["frobnicate"]) else { Issue.record("unknown command should fail"); return }
    }
}

@Suite("CLIRunner")
struct CLIRunnerTests {
    private var config: CLIConfig { CLIConfig(baseURL: URL(string: "http://127.0.0.1:8443")!, token: "t") }

    @Test("cameras list renders a JSON envelope")
    func listJSON() async {
        let outcome = await CLIRunner().run(.camerasList, config: config, api: FakeAPI())
        #expect(outcome.exitCode == 0)
        #expect(outcome.stdout.contains(#""ok":true"#))
        #expect(outcome.stdout.contains(#""command":"cameras list""#))
        #expect(outcome.stdout.contains("Front Door"))
        #expect(outcome.stderr.isEmpty)
    }

    @Test("text mode renders plain lines without an envelope")
    func listText() async {
        var textConfig = config
        textConfig.output = .text
        let outcome = await CLIRunner().run(.camerasList, config: textConfig, api: FakeAPI())
        #expect(outcome.exitCode == 0)
        #expect(outcome.stdout.contains("Front Door"))
        #expect(!outcome.stdout.contains(#""ok""#))
    }

    @Test("API errors exit 1 with the contract code on stderr")
    func apiError() async {
        var camConfig = config
        camConfig.camera = "nope"
        let outcome = await CLIRunner().run(.diagnostics, config: camConfig, api: FakeAPI())
        #expect(outcome.exitCode == 1)
        #expect(outcome.stderr.contains("camera_not_found"))
        #expect(outcome.stdout.isEmpty)
    }

    @Test("unreachable server exits 3 with setup guidance")
    func unreachable() async {
        let fake = FakeAPI()
        fake.failure = ReolensClientError.unreachable("Cannot reach the Reolens server")
        let outcome = await CLIRunner().run(.health, config: config, api: fake)
        #expect(outcome.exitCode == 3)
        #expect(outcome.stderr.contains("Local API"))
    }

    @Test("recordings download saves the named camera's clip and prints where")
    func recordingsDownload() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fake = FakeAPI()
        fake.cams = [CameraResource(id: "CAM-1", displayName: "Hub", kind: .hub, channelCount: 2, online: true)]
        fake.hubChannels["CAM-1"] = [ChannelResource(id: 0, name: "Garage", online: true), ChannelResource(id: 4, name: "Porch", online: true)]
        let porch = CLIConfig(baseURL: config.baseURL, token: "t", camera: "Porch")
        let outcome = await CLIRunner(clipsFolder: folder).run(.recordingsDownload(id: "a/clip.mp4"), config: porch, api: fake)
        #expect(outcome.exitCode == 0)
        let file = folder.appendingPathComponent("Porch clip.mp4")
        #expect(outcome.stdout.contains(#""file":"\#(file.path)""#))
        #expect(try String(contentsOf: file, encoding: .utf8) == "CAM-1/4/a/clip.mp4")
    }

    @Test("snapshot writes exact bytes to the requested file")
    func snapshot() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("reolens-cli-tests-\(UUID().uuidString)")
        let file = directory.appendingPathComponent("snap.jpg")
        var camConfig = config
        camConfig.camera = "Front Door"
        let outcome = await CLIRunner().run(.snapshot(file: file.path), config: camConfig, api: FakeAPI())
        #expect(outcome.exitCode == 0)
        #expect(try Data(contentsOf: file) == Data([1, 2, 3]))
        try? FileManager.default.removeItem(at: directory)
    }

    @Test("--camera takes the name of a camera on a hub; naming the hub still means channel 0")
    func hubCameraNames() async {
        let fake = FakeAPI()
        fake.cams.append(CameraResource(id: "HUB-1", displayName: "Hub", kind: .hub, channelCount: 2, online: true))
        fake.hubChannels["HUB-1"] = [ChannelResource(id: 4, name: "Porch", online: true), ChannelResource(id: 7, name: "Garage", online: true)]
        fake.eventList = [4, 7].map { EventResource(id: "E\($0)", cameraID: "HUB-1", channel: $0, kind: .ai, timestamp: Date(timeIntervalSince1970: 0)) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("reolens-cli-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        func run(_ command: CLICommand, camera: String, channel: Int? = nil) async -> CLIOutcome {
            var camConfig = config
            camConfig.camera = camera
            camConfig.channel = channel ?? 0
            camConfig.channelExplicit = channel != nil
            return await CLIRunner().run(command, config: camConfig, api: fake)
        }
        #expect(await run(.snapshot(file: file.path), camera: "porch").stdout.contains(#""channel":4"#))
        #expect(await run(.snapshot(file: file.path), camera: "Hub").stdout.contains(#""channel":0"#))
        #expect(await run(.snapshot(file: file.path), camera: "Porch", channel: 7).exitCode == CLIExit.apiError)
        #expect(await run(.reboot, camera: "Porch").exitCode == CLIExit.apiError)
        let events = await run(.events(maxEvents: nil, detections: nil), camera: "Garage").stdout
        #expect(events.contains("E7") && !events.contains("E4"))
    }

    @Test("timed ptz jog moves then stops")
    func ptzJog() async {
        let fake = FakeAPI()
        var camConfig = config
        camConfig.camera = "CAM-1"
        let outcome = await CLIRunner().run(.ptz(PTZCommand(op: .left), durationMs: 1), config: camConfig, api: fake)
        #expect(outcome.exitCode == 0)
        #expect(fake.ptzOps == [.left, .stop])
    }

    @Test("text output ends a clip's line with its description")
    func recordingLines() {
        let start = Date(timeIntervalSince1970: 0), end = Date(timeIntervalSince1970: 30)
        let clips = [
            RecordingResource(id: "a", start: start, end: end, triggers: [.person], description: "Person standing by a door"),
            RecordingResource(id: "b", start: start, end: end, triggers: [.vehicle]),
        ]
        #expect(TextRender.recordings(RecordingPage(items: clips)) == """
            1970-01-01T00:00:00Z  a  30s  person  Person standing by a door
            1970-01-01T00:00:00Z  b  30s  vehicle
            """)
        // From an app that ignores --text: no match on this page, but maybe on the next.
        #expect(TextRender.recordings(RecordingPage(items: [], nextCursor: "abc")) == "next: --cursor abc")
        #expect(TextRender.recordings(RecordingPage(items: [])) == "No recordings in window")
    }

    @Test("a described event shows its sentence in place of the detection, and counts toward --max-events")
    func describedEvent() async {
        let fake = FakeAPI()
        fake.eventList = [(EventKind.ai, nil), (.described, "Person standing by a door"), (.motionStop, nil)].map {
            EventResource(id: "E", cameraID: "CAM-1", channel: 0, kind: $0.0, detection: .person, timestamp: Date(timeIntervalSince1970: 0), description: $0.1)
        }
        var text = config
        text.output = .text
        let outcome = await CLIRunner().run(.events(maxEvents: 2, detections: nil), config: text, api: fake)
        #expect(outcome.stdout == """
            1970-01-01T00:00:00Z  CAM-1 ch0  person
            1970-01-01T00:00:00Z  CAM-1 ch0  Person standing by a door

            """)
    }

    @Test("events honor --max-events")
    func eventsBounded() async {
        let fake = FakeAPI()
        fake.eventList = (1...5).map { i in
            EventResource(id: "E\(i)", cameraID: "CAM-1", channel: 0, kind: .ai, detection: .person, timestamp: Date(timeIntervalSince1970: TimeInterval(i)))
        }
        let outcome = await CLIRunner().run(.events(maxEvents: 2, detections: nil), config: config, api: fake)
        #expect(outcome.exitCode == 0)
        #expect(outcome.stdout.split(separator: "\n").count == 2)
    }
}

extension CLIRunnerTests {
    @Test("events against a stopped server exit 3 instead of silent success")
    func eventsUnreachable() async {
        let fake = FakeAPI()
        fake.failure = ReolensClientError.unreachable("Cannot reach the Reolens server")
        let outcome = await CLIRunner().run(.events(maxEvents: 1, detections: nil), config: config, api: fake)
        #expect(outcome.exitCode == 3)
        #expect(outcome.stderr.contains("unreachable"))
    }

    @Test("an event stream that ends before any event is an error (a refused one ends at once)")
    func eventsRefused() async {
        let outcome = await CLIRunner().run(.events(maxEvents: nil, detections: nil), config: config, api: FakeAPI())
        #expect(outcome.exitCode == CLIExit.apiError)
        #expect(outcome.stderr.contains("stream_ended"))
    }

    @Test("events with a bad token exit 1 instead of silent success")
    func eventsUnauthorized() async {
        let fake = FakeAPI()
        fake.failure = APIError.unauthorized()
        let outcome = await CLIRunner().run(.events(maxEvents: 1, detections: nil), config: config, api: fake)
        #expect(outcome.exitCode == 1)
        #expect(outcome.stderr.contains("unauthorized"))
    }
}
