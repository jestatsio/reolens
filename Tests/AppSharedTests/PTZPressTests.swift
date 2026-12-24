import Testing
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
