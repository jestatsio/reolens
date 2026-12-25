#if DEBUG
import ReolinkAPI
import SwiftUI

/// Follow the Action with invented cameras, for previews and pictures of the screen. It
/// asks no camera, so there is no picture in the video.
struct FollowDemo: View {
    enum Kind: String, CaseIterable { case motion, quietPart, loadingClip, skipped, ended, looking, noMotion, noTimes, noAnswer }

    @State private var player: FollowPlayer
    @State private var store: CameraStore?

    init(_ kind: Kind = .motion) { _player = State(wrappedValue: Self.player(kind)) }

    var body: some View {
        ZStack {
            if let store {
                FollowView(day: Self.day, player: player).environment(store)
            }
        }
        .task {
            guard let sample = SampleCamera(footage: Self.emptyFootage()) else { return }
            store = await DemoHome.makeStore(sample)
        }
    }

    /// The demo's store wants its files to be there. Nothing here plays them.
    private static func emptyFootage() -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "follow-preview")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for channel in SampleCamera.channels {
            for type in ["mp4", "jpg"] { try? Data().write(to: folder.appending(path: "demo-\(channel.slug).\(type)")) }
        }
        return folder
    }

    // MARK: - Invented cameras

    /// Long gone, so that no text is about today.
    private static let day = DateInterval(start: RecordingsDemo.sampleDay, duration: 86_400)
    private static let noon = day.start + 12 * 3600

    private static func player(_ kind: Kind) -> FollowPlayer {
        let player = FollowPlayer(cameras: RecordingsDemo.cameras, at: noon) { stop in
            let isBroken = kind == .skipped && stop.camera.channel == 1
            return StandingClip(stop, kind == .loadingClip ? .loading : isBroken ? .failed : .playing)
        }
        for (channel, camera) in RecordingsDemo.cameras.enumerated() {
            player.update(row(kind, channel, camera))
        }
        player.tick()
        switch kind {
        case .quietPart: player.stay(on: RecordingsDemo.cameras[2], at: noon + 240)
        case .skipped: player.nextMotion()
        case .ended: player.seek(to: day.end)
        default: break
        }
        return player
    }

    private static func row(_ kind: Kind, _ channel: Int, _ camera: CameraChannelKey) -> FollowRow {
        switch kind {
        case .looking: return FollowRow(camera: camera, state: channel == 0 ? .ready : .loading)
        case .noMotion: return FollowRow(camera: camera, state: .ready)
        case .noAnswer: return FollowRow(camera: camera, state: .failed)
        case .noTimes: return FollowRow(camera: camera, state: .ready, files: [file(camera, -1800, 1800)])
        case .motion, .quietPart, .loadingClip, .skipped, .ended: break
        }
        // The last one doesn't answer.
        guard channel < 3 else { return FollowRow(camera: camera, state: .failed) }
        let hour = file(camera, -1800, 1800), offset = Double(channel) * 45
        let motions: [(TimeInterval, TimeInterval, [DetectionType])] = [
            (-600, 25, [.vehicle]), (0, 40, [.person]), (130, 20, []), (900, 60, [.person, .pet]),
        ]
        return FollowRow(camera: camera, state: .ready, files: [hour], spans: motions.map { start, length, kinds in
            MotionSpan(camera: camera, file: hour, start: noon + start + offset, end: noon + start + offset + length, detections: kinds)
        })
    }

    private static func file(_ camera: CameraChannelKey, _ from: TimeInterval, _ to: TimeInterval) -> SearchFile {
        SearchFile(name: "demo-\(camera.channel)", StartTime: ReolinkTime(date: noon + from), EndTime: ReolinkTime(date: noon + to))
    }
}

/// A clip that never moves, so that the screen stays as it is.
@MainActor
private final class StandingClip: FollowClip {
    let state: FollowClipState
    /// Moves a little each time, or the player would take it for stuck.
    var position: TimeInterval {
        steps += 1
        return start + Double(steps % 2) * 0.01
    }
    private let start: TimeInterval
    private var steps = 0

    init(_ stop: FollowStop, _ state: FollowClipState) {
        self.state = state
        start = stop.from.timeIntervalSince(stop.file.startDate ?? stop.from)
    }

    func play() {}
    func pause() {}
    func close() {}
}

#Preview("Motion") { FollowDemo() }
#Preview("Stays on a camera") { FollowDemo(.quietPart) }
#Preview("A clip loads") { FollowDemo(.loadingClip) }
#Preview("A clip was skipped") { FollowDemo(.skipped) }
#Preview("The end of the day") { FollowDemo(.ended) }
#Preview("Looking") { FollowDemo(.looking) }
#Preview("No motion") { FollowDemo(.noMotion) }
#Preview("No motion times") { FollowDemo(.noTimes) }
#Preview("No answer") { FollowDemo(.noAnswer) }
#Preview("Largest text") { FollowDemo().dynamicTypeSize(.accessibility5) }
#endif
