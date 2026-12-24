import AVFoundation
import Foundation
import Testing

@Suite("The demo's footage")
struct DemoFootageTests {
    static let folder = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Resources/DemoHome")

    @Test("is complete and under 20 MB")
    func size() throws {
        let files = try FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.fileSizeKey], options: .skipsHiddenFiles)
        let names = ["backyard", "driveway", "front-door", "garage"].flatMap { ["demo-\($0).jpg", "demo-\($0).mp4"] }
        #expect(files.map(\.lastPathComponent).sorted() == names)
        #expect(try files.reduce(0) { try $0 + ($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) } < 20_000_000)
    }

    @Test("is 12 seconds of silent H.264", arguments: ["backyard", "driveway", "front-door", "garage"])
    func format(slug: String) async throws {
        let asset = AVURLAsset(url: Self.folder.appending(path: "demo-\(slug).mp4"))
        #expect(try await asset.load(.duration).seconds == 12)
        #expect(try await asset.load(.tracks).count == 1)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: 1280, height: 720))
        #expect(try await track.load(.nominalFrameRate) == 15)
        #expect(try await track.load(.requiresFrameReordering) == false)
        #expect(try await track.load(.formatDescriptions).first?.mediaSubType == .h264)
    }
}
