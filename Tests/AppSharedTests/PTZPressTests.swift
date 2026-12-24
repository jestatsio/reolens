import Testing
import Foundation
import ReolinkAPI
@testable import AppShared

@Suite("Hold to move", .timeLimit(.minutes(1)))
@MainActor
struct PTZPressTests {
    private let press = PTZPress()
    private let camera = FakePTZCamera()

    @Test("sends one move at a time, and again once the camera has answered")
    func oneMoveAtATime() async {
        for _ in 1...5 { press.move(.left, send: camera.send) }
        await until { !camera.sent.isEmpty }
        press.move(.left, send: camera.send)
        #expect(camera.sent == [.left])

        camera.answers.release()
        await until {
            press.move(.left, send: camera.send)
            return camera.sent.count == 2
        }
        #expect(camera.sent == [.left, .left])
    }

    @Test("steers to where the finger rests, even if the camera was busy when it got there")
    func steers() async {
        press.move(.left, send: camera.send)
        press.move(.leftUp, send: camera.send)
        press.move(.up, send: camera.send)
        camera.answers.release()
        await until { camera.sent.count == 2 }
        press.halt(send: camera.send)
        await until { camera.sent.count == 3 }
        #expect(camera.sent == [.left, .up, .stop])
    }

    @Test("letting go while the camera is busy sends no other direction after the stop")
    func stopsWhileSteering() async {
        press.move(.left, send: camera.send)
        press.move(.up, send: camera.send)
        press.halt(send: camera.send)
        await until { camera.sent.count == 2 }
        camera.answers.release()
        for _ in 1...100 { await Task.yield() }
        #expect(camera.sent == [.left, .stop])
    }

    @Test("stops once, without waiting for the move, and the next press moves at once")
    func stopsOnce() async {
        press.halt(send: camera.send)   // nothing is moving yet
        press.move(.left, send: camera.send)
        press.halt(send: camera.send)
        press.halt(send: camera.send)
        press.move(.up, send: camera.send)
        press.halt(send: camera.send)
        await until { camera.sent.count >= 4 }
        #expect(camera.sent == [.left, .stop, .up, .stop])
        camera.answers.release()
    }
}

@Suite("A lost stop is sent again")
@MainActor
struct PTZSenderTests {
    @MainActor
    private final class Camera {
        var tries = 0
        var whilePaused: @MainActor () async -> Void = {}
    }

    private let camera = Camera()
    private let sender: PTZSender

    init() {
        sender = PTZSender(sleep: { [camera] _ in await camera.whilePaused() })
    }

    private func tries(_ op: PtzOp, _ error: any Error, worksOnTry last: Int = .max) async -> Int {
        camera.tries = 0
        await sender.send(op, to: 0) { [camera] in
            camera.tries += 1
            if camera.tries < last { throw error }
        }
        return camera.tries
    }

    @Test("up to three times, but a move only once, and not after a failed login")
    func again() async {
        #expect(await tries(.stop, URLError(.timedOut)) == 3)
        #expect(await tries(.stop, URLError(.timedOut), worksOnTry: 2) == 2)
        #expect(await tries(.left, URLError(.timedOut)) == 1)
        #expect(await tries(.stop, ReolinkClientError.loginFailed(nil)) == 1)
    }

    @Test("not once the same camera moves again")
    func newPress() async {
        camera.whilePaused = { [sender] in await sender.send(.left, to: 1) {} }
        #expect(await tries(.stop, URLError(.timedOut)) == 3)
        camera.whilePaused = { [sender] in await sender.send(.left, to: 0) {} }
        #expect(await tries(.stop, URLError(.timedOut)) == 1)
    }
}

@Suite("Which controls a camera has")
struct CameraMovesTests {
    @Test("only what the camera says it has, and all of it if it doesn't say")
    func ptzType() {
        let every = CameraMoves.everyDirection
        #expect(CameraMoves(ptzType: 0) == .init(directions: [], zooms: false))
        #expect(CameraMoves(ptzType: 1) == .init(directions: [], zooms: true))
        for noZoom in [3, 6] { #expect(CameraMoves(ptzType: noZoom) == .init(directions: every, zooms: false)) }
        #expect(CameraMoves(ptzType: 7) == .init(directions: [.left, .right], zooms: false))
        for unknown in [nil, 2, 5, 99] { #expect(CameraMoves(ptzType: unknown) == .init(directions: every, zooms: true)) }
    }

    @Test("each part of the round pad moves its own way, and the center doesn't move")
    func pad() {
        func direction(_ x: CGFloat, _ y: CGFloat, of directions: [PtzOp] = CameraMoves.everyDirection) -> PtzOp? {
            CameraMoves.direction(at: CGPoint(x: x, y: y), padSize: 100, of: directions)
        }
        #expect(direction(50, 50) == nil)
        #expect(direction(50, 10) == .up)
        #expect(direction(58, 10) == .up)
        #expect(direction(80, 20) == .rightUp)
        #expect(direction(90, 50) == .right)
        #expect(direction(80, 80) == .rightDown)
        #expect(direction(50, 90) == .down)
        #expect(direction(20, 80) == .leftDown)
        // A finger can leave the pad while it holds.
        #expect(direction(-200, 60) == .left)
        #expect(direction(20, 20) == .leftUp)
        // A camera that only turns sideways.
        #expect(direction(50, 10, of: [.left, .right]) == nil)
        #expect(direction(80, 20, of: [.left, .right]) == .right)
    }
}

@Suite("Controls over the video fade out", .timeLimit(.minutes(1)))
@MainActor
struct ControlsFadeTests {
    /// Moves on only when someone sleeps.
    @MainActor
    private final class Clock {
        var now = ContinuousClock.now
        var whileAsleep: () -> Void = {}
    }

    private let clock = Clock()
    private let fade: ControlsFade

    init() {
        fade = ControlsFade(now: { [clock] in clock.now }, sleep: { [clock] duration in
            clock.now += duration
            clock.whileAsleep()
        })
    }

    @Test("5 seconds after the last use")
    func afterUse() async {
        let start = clock.now
        var moved = false
        clock.whileAsleep = { [fade, clock] in
            guard !moved else { return }
            moved = true
            clock.now -= .seconds(2)
            fade.show()
            clock.now += .seconds(2)
        }
        await fade.hideWhenUnused()
        #expect(!fade.isShown)
        #expect(clock.now - start == .seconds(8))
    }

    @Test("not during a press, and a tap doesn't hide them then")
    func duringUse() async {
        fade.keep(.moving, true)
        await fade.hideWhenUnused()
        fade.tap()
        #expect(fade.isShown)
        fade.keep(.pointing, true)
        fade.keep(.moving, false)
        await fade.hideWhenUnused()
        #expect(fade.isShown)
        fade.keep(.pointing, false)
        await fade.hideWhenUnused()
        #expect(!fade.isShown)
    }

    @Test("a tap hides and shows them, a click only shows them")
    func tap() {
        fade.tap()
        #expect(!fade.isShown)
        fade.tap()
        #expect(fade.isShown)
        fade.hasPointer = true
        fade.tap()
        #expect(fade.isShown)
    }
}

/// Records what it is sent, and answers only when the test says so.
@MainActor
private final class FakePTZCamera {
    let answers = AsyncSignal()
    private(set) var sent: [PtzOp] = []

    func send(_ op: PtzOp) async {
        sent.append(op)
        if sent.count == 1 { await answers.wait() }
    }
}

/// Lets the main actor's other work run until `condition` holds, or the
/// test's time limit cancels it.
@MainActor
func until(_ condition: () -> Bool) async {
    while !condition(), !Task.isCancelled { await Task.yield() }
}
