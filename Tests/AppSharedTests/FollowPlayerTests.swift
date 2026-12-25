import Foundation
import ReolinkAPI
import Testing
@testable import AppShared

@MainActor
private final class FakeClip: FollowClip {
    var state: FollowClipState
    var position: TimeInterval
    private(set) var isClosed = false

    init(_ state: FollowClipState, at position: TimeInterval) {
        self.state = state
        self.position = position
    }

    func play() { if state == .paused { state = .playing } }
    func pause() { if state == .playing { state = .paused } }
    func close() { isClosed = true }
}

/// A player with clips and a clock of its own.
@MainActor
private final class Rig {
    /// Names of files that never load, and that fail at once.
    var stuck: Set<String> = [], broken: Set<String> = []
    /// How many seconds before the asked time a clip starts, as at a key frame.
    var early: TimeInterval = 0
    private(set) var clips: [FakeClip] = []
    /// Every clip made, as "Driveway 30".
    private(set) var opened: [String] = []
    private(set) var mostAtOnce = 0
    private(set) var player: FollowPlayer!
    private var now = ContinuousClock.now

    init(_ rows: [FollowRow], at time: Date = FollowSample.day.start, alert: CameraChannelKey? = nil) {
        player = FollowPlayer(
            cameras: rows.map(\.camera), at: time, alertCamera: alert,
            makeClip: { [unowned self] in self.make($0) }, clock: { [unowned self] in self.now })
        for row in rows { player.update(row) }
    }

    private func make(_ stop: FollowStop) -> FakeClip {
        let name = stop.file.name
        let clip = FakeClip(
            stuck.contains(name) ? .loading : broken.contains(name) ? .failed : .paused,
            at: max(0, stop.from.timeIntervalSince(stop.file.startDate!) - early))
        clips.append(clip)
        opened.append(text(stop.camera, stop.from))
        mostAtOnce = max(mostAtOnce, open)
        return clip
    }

    var open: Int { clips.count { !$0.isClosed } }
    var picture: String { player.current.map { text($0.stop.camera, player.time) } ?? "" }

    private func text(_ camera: CameraChannelKey, _ time: Date) -> String {
        "\(camera.label) \(Int(time.timeIntervalSince(FollowSample.ten).rounded()))"
    }

    func run(_ seconds: Int) {
        for _ in 0..<seconds {
            now += .seconds(1)
            for clip in clips where !clip.isClosed && clip.state == .playing { clip.position += 1 }
            player.tick()
        }
    }
}

extension FollowSample {
    /// A camera that answered, with one file for each motion.
    static func row(_ camera: CameraChannelKey, _ times: (TimeInterval, TimeInterval)...) -> FollowRow {
        let spans = times.map { span(camera, $0.0, $0.1) }
        return FollowRow(camera: camera, state: .ready, files: spans.map(\.file), spans: spans)
    }

    @MainActor
    @Suite("Follow the Action") struct FollowPlayerTests {
        @Test("a walk past three cameras plays in order without a touch, with two clips at most")
        func walk() {
            let rig = Rig([row(door, (30, 50)), row(drive, (0, 20)), row(yard, (300, 320))])
            rig.player.tick()
            #expect(rig.picture == "Driveway 0")
            rig.run(20)
            #expect(rig.picture == "Front Door 30")
            rig.run(20)
            #expect(rig.picture == "Backyard 300")
            rig.run(19)
            #expect(!rig.player.isFinished)
            rig.run(1)
            #expect(rig.player.isFinished)
            #expect(rig.opened == ["Driveway 0", "Front Door 30", "Backyard 300"])
            #expect(rig.mostAtOnce == 2)
            rig.player.close()
            #expect(rig.open == 0)
        }

        @Test("the next clip loads 15 seconds ahead and waits for its turn")
        func loadsAhead() {
            let rig = Rig([row(door, (0, 60)), row(drive, (70, 90))])
            rig.player.tick()
            rig.run(44)
            #expect(rig.clips.count == 1)
            rig.run(1)
            #expect(rig.clips.count == 2 && rig.clips.last?.state == .paused)
            rig.run(15)
            #expect(rig.clips.last?.state == .playing && rig.clips[0].isClosed)
        }

        @Test("while the next clip loads, the last picture stays; after 10 seconds it is skipped")
        func slowClip() {
            let rig = Rig([row(door, (0, 20)), row(drive, (30, 50)), row(yard, (60, 80))])
            rig.stuck = ["Driveway-30"]
            rig.player.tick()
            rig.run(20)
            #expect(rig.player.isWaiting && rig.picture == "Front Door 20")
            #expect(!rig.clips[0].isClosed && rig.clips[0].state == .paused)
            rig.run(10)
            #expect(rig.player.isWaiting)
            rig.run(1)
            #expect(rig.picture == "Backyard 60" && rig.player.skipped == drive)
            rig.run(20)
            #expect(rig.player.skipped == nil)
        }

        @Test("a camera that fails twice is left out until its row is tapped")
        func brokenCamera() {
            let rig = Rig([row(door, (0, 20), (100, 120), (200, 220)), row(drive, (300, 320))])
            rig.broken = ["Front Door-0", "Front Door-100", "Front Door-200"]
            rig.player.tick()
            rig.run(3)
            #expect(rig.opened == ["Front Door 0", "Front Door 100", "Driveway 300"])
            rig.broken = []
            rig.player.stay(on: door, at: ten + 205)
            #expect(rig.picture == "Front Door 205")
        }

        @Test("a tapped row stays, file after file, until Follow; then the motion on screen goes on without a break")
        func staysAndFollows() {
            let hour = file("hour", 0, 3600), later = file("later", 3600, 7200)
            let moving = MotionSpan(camera: drive, file: hour, start: ten + 3000, end: ten + 3020, detections: [])
            let rig = Rig([
                row(door, (2900, 2920), (3010, 3040)),
                FollowRow(camera: drive, state: .ready, files: [hour, later], spans: [moving]),
            ])
            rig.player.tick()
            rig.player.stay(on: drive, at: ten + 2905)
            rig.run(100)
            #expect(rig.picture == "Driveway 3005")
            let opened = rig.clips.count
            rig.player.follow()
            #expect(rig.clips.count == opened)
            rig.run(15)
            #expect(rig.picture == "Front Door 3020")
            rig.player.stay(on: drive, at: ten + 3595)
            rig.run(8)
            #expect(rig.picture == "Driveway 3603")
        }

        @Test("tapping the camera on screen keeps its clip and only stops the jumping")
        func staysOnCurrent() {
            let rig = Rig([row(door, (0, 20)), row(drive, (30, 50))])
            rig.player.tick()
            rig.run(10)
            rig.player.stay(on: door, at: rig.player.time)
            #expect(rig.open == 1)
            rig.run(30)
            #expect(rig.player.isFinished && rig.picture == "Front Door 20")
        }

        @Test("a call pauses it, and it isn't taken for a clip that is stuck")
        func phoneCall() {
            let rig = Rig([row(door, (0, 60)), row(drive, (70, 90))])
            rig.player.tick()
            rig.run(5)
            rig.clips[0].pause()
            rig.run(60)
            #expect(rig.player.isPaused && rig.picture == "Front Door 5" && rig.clips.count == 1)
            rig.player.togglePause()
            rig.run(5)
            #expect(rig.picture == "Front Door 10")
        }

        @Test("pausing while a clip loads skips nothing, and play asks for it again")
        func pausedWhileLoading() {
            let rig = Rig([row(door, (0, 20)), row(drive, (30, 50))])
            rig.stuck = ["Driveway-30"]
            rig.player.tick()
            rig.run(20)
            rig.player.togglePause()
            rig.clips.last?.state = .failed
            rig.run(60)
            #expect(rig.player.isWaiting && rig.player.skipped == nil)
            rig.stuck = []
            rig.player.togglePause()
            #expect(rig.picture == "Driveway 30" && rig.open == 1)
        }

        @Test("a clip shorter than its times goes on to the next one")
        func shortVideo() {
            let rig = Rig([row(door, (0, 20)), row(drive, (30, 50))])
            rig.player.tick()
            rig.run(12)
            rig.clips[0].state = .ended
            rig.run(1)
            #expect(rig.picture == "Driveway 30")
        }

        @Test("a clip that breaks while playing gets one more try from the same place")
        func triesAgain() {
            let rig = Rig([row(door, (0, 60)), row(drive, (70, 90))])
            rig.player.tick()
            rig.run(20)
            rig.clips[0].state = .failed
            rig.run(1)
            #expect(rig.opened == ["Front Door 0", "Front Door 20"])
            rig.run(5)
            #expect(rig.picture == "Front Door 25")
            rig.clips[1].state = .failed
            rig.run(1)
            #expect(rig.picture == "Driveway 70")
        }

        @Test("a picture that stands still for 10 seconds gets one more try, too")
        func standsStill() {
            let rig = Rig([row(door, (0, 60)), row(drive, (70, 90))])
            rig.player.tick()
            rig.run(20)
            rig.clips[0].state = .waiting
            rig.run(10)
            #expect(rig.clips.count == 1)
            rig.run(1)
            #expect(rig.opened == ["Front Door 0", "Front Door 20"])
            #expect(rig.clips[1].state == .playing && rig.open == 1)
        }

        @Test("motion that arrives after the end plays by itself; before the end it can change what comes next")
        func newMotion() {
            let rig = Rig([row(door, (0, 20)), row(drive, (100, 120))])
            rig.player.tick()
            rig.run(10)
            rig.player.update(row(door, (0, 20), (50, 60)))
            rig.run(10)
            #expect(rig.picture == "Front Door 50")
            rig.run(30)
            #expect(rig.player.isFinished)
            rig.player.update(FollowRow(camera: drive, state: .failed))
            #expect(rig.player.isFinished && rig.player.rows[1].spans.count == 1)
            rig.player.update(row(drive, (100, 120), (400, 410)))
            #expect(rig.picture == "Driveway 400")
        }

        @Test("an alert opens its own motion, and leaving the app stops all loading")
        func alertAndRest() {
            let rig = Rig([row(door, (0, 60)), row(drive, (55, 90)), FollowRow(camera: yard)], at: ten + 57, alert: drive)
            rig.player.tick()
            #expect(rig.picture == "Driveway 55")

            let second = Rig([row(door, (0, 60)), row(drive, (70, 90))])
            second.player.tick()
            second.run(50)
            #expect(second.open == 2)
            second.player.rest()
            second.run(60)
            #expect(second.open == 1 && second.picture == "Front Door 50")
            second.player.togglePause()
            second.run(10)
            #expect(second.picture == "Driveway 70")
        }

        @Test("leaving the app while a clip loads, or after the end, doesn't get it stuck")
        func restsAnywhere() {
            let rig = Rig([row(door, (0, 20)), row(drive, (30, 50))])
            rig.stuck = ["Driveway-30"]
            rig.player.tick()
            rig.run(20)
            rig.player.rest()
            rig.run(60)
            #expect(rig.open == 1 && rig.player.isWaiting)
            rig.stuck = []
            rig.player.togglePause()
            #expect(rig.picture == "Driveway 30")
            rig.run(20)
            #expect(rig.player.isFinished)
            rig.player.rest()
            rig.player.update(row(door, (0, 20), (60, 80)))
            #expect(rig.picture == "Front Door 60" && !rig.player.isPaused)
        }

        @Test("it waits for every camera, but no longer than 10 seconds when there is something to show")
        func waitsForCameras() {
            let rig = Rig([row(door, (30, 50)), FollowRow(camera: yard)])
            rig.run(10)
            #expect(rig.clips.isEmpty)
            rig.run(1)
            #expect(rig.picture == "Front Door 30")

            let empty = Rig([row(door), FollowRow(camera: yard)])
            empty.run(30)
            #expect(!empty.player.isFinished)
            empty.player.update(row(yard, (60, 80)))
            empty.run(1)
            #expect(empty.picture == "Backyard 60")
        }

        @Test("Next, Previous and the timeline go where they say")
        func buttons() {
            let rig = Rig([row(door, (0, 20), (200, 220)), row(drive, (100, 120))])
            rig.player.tick()
            rig.run(5)
            rig.player.nextMotion()
            #expect(rig.picture == "Driveway 100")
            rig.run(5)
            rig.player.previousMotion()
            #expect(rig.picture == "Driveway 100")
            rig.player.previousMotion()
            #expect(rig.picture == "Front Door 0")
            rig.player.seek(to: ten + 110)
            #expect(rig.picture == "Driveway 110")
            rig.player.seek(to: ten + 500)
            #expect(rig.player.isFinished)
            rig.player.stay(on: door, at: ten + 5)
            rig.player.nextMotion()
            #expect(rig.picture == "Front Door 200" && !rig.player.isFollowing)
        }

        @Test("Next goes on, also when the clip started a little early")
        func startsEarly() {
            let hour = file("hour", 0, 3600)
            let spans = [300.0, 1200].map {
                MotionSpan(camera: door, file: hour, start: ten + $0, end: ten + $0 + 20, detections: [])
            }
            let rig = Rig([FollowRow(camera: door, state: .ready, files: [hour], spans: spans)])
            rig.early = 3
            rig.player.tick()
            rig.run(1)
            #expect(rig.picture == "Front Door 300")
            rig.player.nextMotion()
            #expect(rig.picture == "Front Door 1200")
        }

        @Test("a clip that replaces the one that loads gets 10 seconds of its own")
        func replaced() {
            let rig = Rig([row(door, (100, 120)), FollowRow(camera: yard)])
            rig.stuck = ["Front Door-100", "Backyard-50"]
            rig.run(19)
            rig.player.update(row(yard, (50, 70)))
            rig.run(5)
            #expect(rig.opened == ["Front Door 100", "Backyard 50"] && rig.player.skipped == nil)
        }

        @Test("a clip that the camera was still saving is tried again once it is longer")
        func stillSaving() {
            let rig = Rig([row(door, (0, 20))])
            rig.broken = ["Front Door-0"]
            rig.player.tick()
            #expect(rig.player.isFinished)
            rig.broken = []
            rig.player.update(row(door, (0, 20)))
            #expect(rig.player.isFinished)
            rig.player.update(row(door, (0, 40)))
            #expect(rig.picture == "Front Door 0")
        }

        @Test("a day without motion ends at once, with nothing opened")
        func nothing() {
            let rig = Rig([row(door)])
            rig.player.tick()
            #expect(rig.player.isFinished && rig.clips.isEmpty)
        }
    }
}
