import Foundation
import Network
import ReolinkStreaming
import Testing
@testable import AppTVOS

@Suite("Apple TV live view")
@MainActor
struct TVLiveStatusTests {
    /// A real player against a camera in this process, so new words for a
    /// refused password in `ReolinkStreaming` break this test.
    @Test(
        "A refused password isn't shown as a camera that can't be reached", .timeLimit(.minutes(1)),
        arguments: [
            (["401 Unauthorized\r\nWWW-Authenticate: Digest realm=\"r\", nonce=\"n\""], TVLiveStatus.refused),
            (["401 Unauthorized"], .refused),
            (["401 Unauthorized", "404 Not Found"], .refused),
            (["404 Not Found", "401 Unauthorized"], .refused),
            (["404 Not Found"], .failed)
        ]
    )
    func refusedPassword(replies: [String], expected: TVLiveStatus) async throws {
        let (listener, port) = try await camera(main: replies[0], sub: replies.last ?? "")
        defer { listener.cancel() }
        let urls = ["main", "sub"].compactMap { URL(string: "rtsp://127.0.0.1:\(port)/\($0)") }
        let player = LiveVideoPlayer(urls: urls, username: "admin", password: "wrong")
        #expect(TVLiveStatus(player.state) == .connecting)

        player.start()
        while TVLiveStatus(player.state) == .connecting { try await Task.sleep(for: .milliseconds(2)) }
        #expect(TVLiveStatus(player.state) == expected)
    }

    @Test("Only a failure starts over, after 10 seconds and with the app in front", arguments: [
        (TVLiveStatus.failed, true, 1), (.failed, false, 0),
        (.refused, true, 0), (.connecting, true, 0), (.playing, true, 0)
    ])
    func startsOver(status: TVLiveStatus, inFront: Bool, times: Int) async {
        var waits: [Duration] = []
        var restarts = 0
        await status.startOver(inFront: inFront, sleep: { waits.append($0) }) { restarts += 1 }
        #expect(waits == Array(repeating: .seconds(10), count: times))
        #expect(restarts == times)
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
        #expect(TVLiveStatus(nil, details: details, refused: refused) == expected)
        #expect(TVLiveStatus(.connecting, details: details, refused: refused) == .connecting, "Try Again was pressed")
    }

    /// Answers requests for the main and the sub stream, on 127.0.0.1.
    private func camera(main: String, sub: String) async throws -> (NWListener, UInt16) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            Self.answer(main: main, sub: sub, on: connection)
        }
        let ready = AsyncStream<UInt16?> { continuation in
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready: continuation.yield(listener?.port?.rawValue)
                case .failed, .cancelled: continuation.finish()
                default: break
                }
            }
        }
        listener.start(queue: .main)
        for await port in ready { return (listener, try #require(port)) }
        throw CancellationError()
    }

    private nonisolated static func answer(main: String, sub: String, on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            guard let data, !isComplete, error == nil else { return connection.cancel() }
            let text = String(decoding: data, as: UTF8.self)
            let status = text.contains("/main") ? main : sub
            let sequence = text.split(separator: "\r\n").first { $0.hasPrefix("CSeq:") } ?? ""
            connection.send(content: Data("RTSP/1.0 \(status)\r\n\(sequence)\r\n\r\n".utf8), completion: .contentProcessed { _ in })
            answer(main: main, sub: sub, on: connection)
        }
    }
}
