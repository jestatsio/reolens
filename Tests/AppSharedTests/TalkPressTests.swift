import Testing
import Foundation
@testable import AppShared

@Suite("Hold to talk", .timeLimit(.minutes(1)))
@MainActor
struct TalkPressTests {
    private let talk = TalkPress()
    private let camera = FakeTalkCamera()

    @Test("letting go while connecting stops it as soon as it connects")
    func letGoWhileConnecting() async {
        talk.press(start: camera.start)
        await until { camera.starts == 1 }
        talk.release()
        #expect(camera.stops == 0)

        camera.connects.release()
        await until { camera.stops == 1 }
        #expect(!talk.isTalking)
    }

    @Test("a failed connection leaves talk off, and the next press tries again")
    func failedConnection() async {
        camera.connects.release()
        camera.stopAnswer.release()
        camera.fails = true
        talk.press(start: camera.start)
        await until { talk.error != nil }
        // Not the system's text, which can hold the camera's address.
        #expect(talk.error == "Couldn't start talking. Try again in a moment.")
        #expect(!talk.isTalking)
        #expect(!talk.isHeld)

        camera.fails = false
        talk.press(start: camera.start)
        await until { talk.isTalking }
        #expect(talk.error == nil)
        #expect(camera.starts == 2)
    }

    @Test("two presses never make two sessions")
    func pressedTwice() async {
        talk.press(start: camera.start)
        talk.press(start: camera.start)
        await until { camera.starts == 1 }
        talk.release()
        talk.press(start: camera.start)
        camera.connects.release()
        await until { talk.isTalking }
        talk.press(start: camera.start)

        talk.release()
        talk.release()
        camera.stopAnswer.release()
        await until { camera.open == 0 }
        #expect(camera.starts == 1)
        #expect(camera.stops == 1)
    }

    @Test("a press while the camera answers the stop starts again")
    func pressedDuringStop() async {
        camera.connects.release()
        talk.press(start: camera.start)
        await until { talk.isTalking }
        talk.release()
        await until { camera.stops == 1 }
        talk.press(start: camera.start)
        #expect(camera.starts == 1)

        camera.stopAnswer.release()
        await until { talk.isTalking }
        #expect(camera.starts == 2)
        #expect(camera.mostOpen == 1)
    }
}

/// Counts talk sessions, and answers only when the test says so.
@MainActor
private final class FakeTalkCamera {
    let connects = AsyncSignal()
    let stopAnswer = AsyncSignal()
    var fails = false
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var open = 0
    private(set) var mostOpen = 0

    func start() async throws -> TalkPress.Stop {
        starts += 1
        await connects.wait()
        if fails { throw URLError(.timedOut) }
        open += 1
        mostOpen = max(mostOpen, open)
        return { [self] in
            stops += 1
            await stopAnswer.wait()
            open -= 1
        }
    }
}
