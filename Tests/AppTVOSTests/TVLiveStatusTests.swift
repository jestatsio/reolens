import Foundation
import ReolinkStreaming
import Synchronization
import Testing
@testable import AppTVOS

@Suite("Apple TV live view")
@MainActor
struct TVLiveStatusTests {
    private nonisolated static let challenge = "401 Unauthorized\r\nWWW-Authenticate: Digest realm=\"r\", nonce=\"n\""

    /// A real player against a camera in this process, so this test breaks if
    /// `ReolinkStreaming` no longer tells a refused password from the rest.
    @Test(
        "A refused password isn't shown as a camera that can't be reached", .timeLimit(.minutes(1)),
        arguments: [
            ([challenge], TVLiveStatus.refused),
            ([challenge, "404 Not Found"], .refused),
            (["404 Not Found", challenge], .refused),
            // Asks for no login that the app can do, so it never gets one.
            (["401 Unauthorized"], .failed),
            (["404 Not Found"], .failed)
        ]
    )
    func refusedPassword(replies: [String], expected: TVLiveStatus) async throws {
        let (listener, port) = try await localCamera { request in
            let status = request.contains("/main") ? replies[0] : replies.last ?? ""
            let sequence = request.split(separator: "\r\n").first { $0.hasPrefix("CSeq:") } ?? ""
            return "RTSP/1.0 \(status)\r\n\(sequence)\r\n\r\n"
        }
        defer { listener.cancel() }
        let urls = ["main", "sub"].compactMap { URL(string: "rtsp://127.0.0.1:\(port)/\($0)") }
        let player = LiveVideoPlayer(urls: urls, username: "admin", password: "wrong")
        #expect(TVLiveStatus(player.state) == .connecting)

        player.start()
        while TVLiveStatus(player.state) == .connecting { try await Task.sleep(for: .milliseconds(2)) }
        #expect(TVLiveStatus(player.state) == expected)
    }

    /// Either can be a camera's way to refuse a password. The silent one takes
    /// the player's eight seconds each time.
    @Test("A camera that closes at the login gets one, and a silent one two, a minute apart", .timeLimit(.minutes(1)), arguments: [
        (nil, TVLiveStatus.refused, []), ("", .unanswered, [.seconds(60)])
    ] as [(String?, TVLiveStatus, [Duration])])
    func loginsWithoutAPress(answer: String?, expected: TVLiveStatus, pauses: [Duration]) async throws {
        let logins = Mutex(0)
        let (listener, port) = try await localCamera { request in
            guard request.contains("Authorization: ") else { return "RTSP/1.0 \(Self.challenge)\r\n\r\n" }
            logins.withLock { $0 += 1 }
            return answer
        }
        defer { listener.cancel() }
        let urls = ["main", "sub"].compactMap { URL(string: "rtsp://127.0.0.1:\(port)/\($0)") }

        var status = TVLiveStatus.connecting
        var memory = TVLoginMemory()
        var waits: [Duration] = []
        var startsOver = true
        while startsOver, waits.count < 3 {
            let player = LiveVideoPlayer(urls: urls, username: "admin", password: "wrong")
            player.start()
            memory.note(.connecting, details: 1)
            while TVLiveStatus(player.state) == .connecting { try await Task.sleep(for: .milliseconds(2)) }
            status = TVLiveStatus(player.state)
            memory.note(status, details: 1)
            player.stop()
            startsOver = false
            await status.startOver(inFront: true, triedAgain: memory.triedAgain, sleep: { waits.append($0) }) { startsOver = true }
        }
        #expect(status == expected)
        #expect(waits == pauses)
        #expect(logins.withLock { $0 } == 1 + pauses.count)
    }

    @Test("Only a failure starts over, after its pause and with the app in front", arguments: [
        (.failed, true, false, [.seconds(10)]), (.failed, true, true, [.seconds(10)]), (.failed, false, false, []),
        (.unanswered, true, false, [.seconds(60)]), (.unanswered, true, true, []), (.unanswered, false, false, []),
        (.refused, true, false, []), (.connecting, true, false, []), (.playing, true, false, [])
    ] as [(TVLiveStatus, Bool, Bool, [Duration])])
    func startsOver(status: TVLiveStatus, inFront: Bool, triedAgain: Bool, pauses: [Duration]) async {
        var waits: [Duration] = []
        var restarts = 0
        await status.startOver(inFront: inFront, triedAgain: triedAgain, sleep: { waits.append($0) }) { restarts += 1 }
        #expect(waits == pauses)
        #expect(restarts == pauses.count)
    }

    /// Without a player: the person went Home and came back.
    @Test("Going Home and back starts nothing after an unanswered login, and keeps its one more try")
    func homeAndBack() {
        var memory = TVLoginMemory()
        var onReturn: TVLiveStatus { TVLiveStatus(nil, details: 1, memory: memory) }
        memory.note(.connecting, details: 1)
        #expect(onReturn == .connecting)
        memory.note(.unanswered, details: 1)
        #expect(onReturn == .unanswered)
        #expect(!memory.triedAgain)

        // During the one more try, and after it.
        for status in [TVLiveStatus.connecting, .unanswered] {
            memory.note(status, details: 1)
            #expect(onReturn == .unanswered)
            #expect(memory.triedAgain)
        }

        // Signed out of iCloud and in again.
        memory.note(.connecting, details: nil)
        #expect(TVLiveStatus(nil, details: nil, memory: memory) == .connecting)
        #expect(onReturn == .unanswered)
        #expect(memory.triedAgain)
    }

    @Test("A picture or new details give an unanswered login its one more try again, another failure doesn't", arguments: [
        (TVLiveStatus.playing, 1, false), (.connecting, 2, false), (.failed, 1, true)
    ])
    func triesAnew(status: TVLiveStatus, details: Int, triedAgain: Bool) {
        var memory = TVLoginMemory()
        for status in [TVLiveStatus.unanswered, .connecting, .unanswered] { memory.note(status, details: 1) }
        memory.note(status, details: details)
        #expect(memory.triedAgain == triedAgain)
        #expect(TVLiveStatus(nil, details: details, memory: memory) == .connecting)
        #expect(TVLiveStatus(nil, details: 1, memory: memory) == .connecting)
    }

    @Test("Closing the screen during the wait, or just after it, starts nothing", arguments: [true, false])
    func closedDuringTheWait(sleepThrows: Bool) async {
        await Task {
            await TVLiveStatus.failed.startOver(inFront: true, sleep: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                if sleepThrows { throw CancellationError() }
            }, { Issue.record("started over") })
        }.value
    }

    @Test("Without a player, only the details that were refused stay refused", arguments: [
        (1, 1, TVLiveStatus.refused), (2, 1, .connecting), (1, nil, .connecting), (nil, 1, .connecting), (nil, nil, .connecting)
    ] as [(Int?, Int?, TVLiveStatus)])
    func staysRefused(details: Int?, refused: Int?, expected: TVLiveStatus) {
        var memory = TVLoginMemory()
        memory.note(.refused, details: refused)
        #expect(TVLiveStatus(nil, details: details, memory: memory) == expected)
        #expect(TVLiveStatus(.connecting, details: details, memory: memory) == .connecting, "Try Again was pressed")
    }
}
