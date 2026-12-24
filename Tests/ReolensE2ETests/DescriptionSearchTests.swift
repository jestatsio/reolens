import Foundation
import Testing
import ReolensCore
@testable import AppShared
@testable import ReolinkAPI

extension EndToEndTests {
    /// A search from the API's entry point to a camera and the saved descriptions.
    ///
    /// Nested in `EndToEndTests`, so it takes turns with its other tests: they
    /// share `MockURLProtocol.server`.
    @Suite("Searching recordings by text", .timeLimit(.minutes(1)))
    @MainActor
    struct DescriptionSearch {
        final class MemoryBackend: CameraListPersistence.Backend {
            var data: Data?
            func read() -> Data? { data }
            func write(_ data: Data) { self.data = data }
            func conflict() -> CameraListPersistence.Conflict? { nil }
            func inOneStep(_ body: () throws -> Void) throws { try body() }
        }

        @Test("a camera that can't say what triggered its clips still finds saved texts, but not trigger names")
        func withoutTriggers() async throws {
            // Around noon yesterday: within the 30 days, and never in an hour a clock change skips.
            let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-12 * 3_600), end = start.addingTimeInterval(30)
            let times = try [start, end].map { String(decoding: try JSONEncoder().encode(ReolinkTime(date: $0)), as: UTF8.self) }
            let camera = MockReolinkServer()
            await camera.alwaysAnswer("Search", with: .text(
                #"[{"cmd":"Search","code":0,"value":{"SearchResult":{"channel":0,"File":[{"name":"clip.mp4","StartTime":\#(times[0]),"EndTime":\#(times[1])}]}}}]"#
            ))
            MockURLProtocol.server = camera
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [MockURLProtocol.self]

            let suite = FileManager.default.temporaryDirectory.appending(path: "search-\(UUID().uuidString)").path
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer {
                defaults.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(atPath: suite + ".plist")
            }
            let store = CameraStore(listPersistence: CameraListPersistence(backend: MemoryBackend()), preferences: AppPreferences(defaults: defaults))
            let entry = CameraEntry(displayName: "Porch", host: "192.0.2.60", port: 80, username: "admin", useHTTPS: false)
            store.cameras = [entry]
            // No event connection, so asking for the clips' triggers fails.
            let session = CameraSession(
                entry: entry, credentials: CameraCredentials(host: entry.host, port: 80, username: "admin", password: "x"),
                urlSession: URLSession(configuration: config)
            )
            session.status = .connected
            store.sessions[entry.id] = session

            let descriptions = EventDescriptions(file: nil, isOn: { true })
            await descriptions.add([EventDescription(
                cameraID: entry.id, channel: 0, cameraName: "Porch", detection: .vehicle, time: start.addingTimeInterval(5), text: "Truck parked by a tree"
            )])
            let api = LiveCameraAPI(store: store, descriptions: descriptions)
            func search(_ text: String?) async throws -> [String] {
                try await api.recordings(entry.id.uuidString, channel: 0, RecordingQuery(from: start, to: end, text: text))
                    .items.map { "\($0.id): \($0.description ?? "-")" }
            }
            #expect(try await search(nil) == ["clip.mp4: Truck parked by a tree"])
            #expect(try await search("truck") == ["clip.mp4: Truck parked by a tree"])
            #expect(try await search("couch") == [])
            let error = await #expect(throws: APIError.self) { try await search("vehicle") }
            #expect(error?.status == 502)
        }
    }
}
