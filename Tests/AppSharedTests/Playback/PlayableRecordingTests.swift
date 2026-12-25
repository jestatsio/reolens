import Foundation
import Testing
@testable import AppShared
import ReolinkAPI

@Suite("PlayableRecording — quality variant resolution")
struct PlayableRecordingTests {

    private func makeVariant(name: String, sizeMB: Int = 5) -> PlayableRecording.Variant {
        PlayableRecording.Variant(
            url: URL(string: "https://hub.test/cgi-bin/api.cgi?cmd=Download&source=\(name)")!,
            file: nil,
            expectedSize: Int64(sizeMB * 1024 * 1024)
        )
    }

    @Test("Both qualities present — initialQuality honored")
    func bothVariantsHonored() {
        let recording = PlayableRecording(
            id: "clip-1",
            displayName: "clip-1.mp4",
            cameraID: UUID(),
            cameraName: "Driveway",
            channel: 0,
            startDate: nil,
            endDate: nil,
            highQuality: makeVariant(name: "main.mp4"),
            lowQuality: makeVariant(name: "sub.mp4"),
            initialQuality: .low
        )
        #expect(recording.initialQuality == .low)
        #expect(recording.canSwitchQuality)
        #expect(recording.availableQualities == [.low, .high])
    }

    @Test("Only high variant — initialQuality falls back to high")
    func onlyHighFallsBack() {
        let recording = PlayableRecording(
            id: "clip-2",
            displayName: "clip-2.mp4",
            cameraID: UUID(),
            cameraName: "Driveway",
            channel: 0,
            startDate: nil,
            endDate: nil,
            highQuality: makeVariant(name: "main.mp4"),
            lowQuality: nil,
            initialQuality: .low
        )
        #expect(recording.initialQuality == .high)
        #expect(!recording.canSwitchQuality)
        #expect(recording.availableQualities == [.high])
    }

    @Test("Only low variant — initialQuality falls back to low")
    func onlyLowFallsBack() {
        let recording = PlayableRecording(
            id: "clip-3",
            displayName: "clip-3.mp4",
            cameraID: UUID(),
            cameraName: "Driveway",
            channel: 0,
            startDate: nil,
            endDate: nil,
            highQuality: nil,
            lowQuality: makeVariant(name: "sub.mp4"),
            initialQuality: .high
        )
        #expect(recording.initialQuality == .low)
        #expect(!recording.canSwitchQuality)
        #expect(recording.availableQualities == [.low])
    }

    @Test("Variant lookup returns the right variant per quality")
    func variantLookup() {
        let high = makeVariant(name: "main.mp4")
        let low = makeVariant(name: "sub.mp4")
        let recording = PlayableRecording(
            id: "clip-4",
            displayName: "clip-4.mp4",
            cameraID: UUID(),
            cameraName: "Driveway",
            channel: 0,
            startDate: nil,
            endDate: nil,
            highQuality: high,
            lowQuality: low,
            initialQuality: .low
        )
        #expect(recording.variant(for: .low)?.url == low.url)
        #expect(recording.variant(for: .high)?.url == high.url)
    }

    @Test("a recording knows where it starts in a file that the camera cut at another moment")
    func startInFile() throws {
        func file(minute: Int, second: Int) throws -> SearchFile {
            func time(_ minute: Int, _ second: Int) -> [String: Int] {
                ["year": 2026, "mon": 12, "day": 24, "hour": 8, "min": minute, "sec": second]
            }
            return try JSONDecoder().decode(SearchFile.self, from: JSONSerialization.data(withJSONObject: [
                "name": "\(minute)-\(second).mp4", "StartTime": time(minute, second), "EndTime": time(minute + 5, second),
            ]))
        }
        func recording(low: SearchFile?) throws -> PlayableRecording {
            let url = URL(string: "https://hub.test/clip")!
            let high = try file(minute: 10, second: 17)
            return PlayableRecording(
                id: "clip", displayName: "clip", cameraID: UUID(), cameraName: "Driveway", channel: 0,
                startDate: high.startDate, endDate: high.endDate,
                highQuality: .init(url: url, file: high), lowQuality: .init(url: url, file: low), initialQuality: .low
            )
        }
        let early = try recording(low: file(minute: 10, second: 0))
        #expect(early.start(in: .low) == 17)
        #expect(early.start(in: .high) == 0)
        #expect(try recording(low: file(minute: 10, second: 20)).start(in: .low) == -3)
        // A saved clip has no times of its own.
        #expect(try recording(low: nil).start(in: .low) == 0)
    }
}
