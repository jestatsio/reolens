import Foundation
import Testing
@testable import ReolinkBaichuan

/// The event connection must notice when the camera is gone, and must leave a
/// camera alone that only has nothing to report.
@Suite("Event connection checks", .timeLimit(.minutes(1)))
struct EventKeepaliveTests {
    private let camera = EventCamera()
    private let pauses = Pauses()

    private func subscribe() async throws -> AsyncStream<BaichuanEvent> {
        let client = BaichuanClient(
            credentials: BaichuanCredentials(host: "192.0.2.30", username: "x", password: "x"), transport: camera
        )
        let events = try await client.subscribeToAlarmEvents(pause: pauses.pause)
        await pauses.begins()
        return events
    }

    /// Ends a number of pauses, each with the check after it.
    private func check(_ times: Int = 1) async {
        for _ in 0..<times {
            pauses.end()
            await pauses.begins()
        }
    }

    @Test("A quiet camera that answers keeps its connection, and is asked for events again")
    func quiet() async throws {
        let events = try await subscribe()
        await check(10)
        #expect(await camera.sent == Array(repeating: BcMessageID.motionRequest, count: 11))
        #expect(await camera.closes == 0)
        withExtendedLifetime(events) {}
    }

    @Test("Once events come, the check no longer asks for them again")
    func pings() async throws {
        var events = try await subscribe().makeAsyncIterator()
        await camera.push()
        #expect(await events.next() != nil)
        await check(4)
        #expect(await camera.sent == [BcMessageID.motionRequest] + Array(repeating: BcMessageID.ping, count: 3))
        #expect(await camera.closes == 0)
    }

    @Test("A camera that stops answering ends the stream, so the session connects again")
    func gone() async throws {
        var events = try await subscribe().makeAsyncIterator()
        await check()
        await camera.stopAnswering()
        await check()
        #expect(await camera.closes == 0)
        pauses.end()
        #expect(await events.next() == nil)
        #expect(await camera.closes == 1)
    }

    @Test("A camera that never answers these checks keeps its connection")
    func neverAnswers() async throws {
        await camera.stopAnswering()
        let events = try await subscribe()
        await check(10)
        #expect(await camera.sent.count == 11)
        #expect(await camera.closes == 0)
        withExtendedLifetime(events) {}
    }

    @Test("A camera that knows only one of the two checks keeps its connection")
    func noPing() async throws {
        await camera.stopAnswering(only: BcMessageID.ping)
        var events = try await subscribe().makeAsyncIterator()
        await check()
        await camera.push()
        #expect(await events.next() != nil)
        await check(6)
        #expect(await camera.sent.filter { $0 == BcMessageID.ping }.count == 5)
        #expect(await camera.closes == 0)
    }

    @Test("A camera that talks is not checked")
    func busy() async throws {
        var events = try await subscribe().makeAsyncIterator()
        for _ in 0..<10 {
            await camera.push()
            #expect(await events.next() != nil)
            await check()
        }
        #expect(await camera.sent == [BcMessageID.motionRequest])
    }

    @Test("The checks end with the stream")
    func ends() async throws {
        let events = try await subscribe()
        let listening = Task { for await _ in events {} }
        listening.cancel()
        // Hangs until the time limit if the checks go on.
        await pauses.canceled()
        #expect(await camera.sent == [BcMessageID.motionRequest])
    }
}

/// The pauses between checks, which end when the test says so.
private final class Pauses: Sendable {
    private let begun = AsyncStream<Void>.makeStream()
    private let ended = AsyncStream<Void>.makeStream()
    private let stopped = AsyncStream<Void>.makeStream()

    @Sendable func pause() async throws {
        begun.continuation.yield()
        for await _ in ended.stream { return }
        stopped.continuation.yield()
        throw CancellationError()
    }

    func begins() async { for await _ in begun.stream { return } }
    func end() { ended.continuation.yield() }
    func canceled() async { for await _ in stopped.stream { return } }
}

private actor EventCamera: BcMessageTransport {
    private(set) var sent: [UInt32] = []
    private(set) var closes = 0
    private var silent: (UInt32) -> Bool = { _ in false }
    private var streams: [AsyncStream<BcMessage>.Continuation] = []

    func stopAnswering(only msgID: UInt32? = nil) { silent = { msgID == nil || $0 == msgID } }
    func push() { for stream in streams { stream.yield(Self.message(BcMessageID.motion)) } }

    func connect() async throws {}
    func close() async {
        closes += 1
        for stream in streams { stream.finish() }
        streams = []
    }
    func subscribe() async -> AsyncStream<BcMessage> {
        let (stream, continuation) = AsyncStream<BcMessage>.makeStream()
        streams.append(continuation)
        return stream
    }
    func nextMessageNumber() async -> UInt16 { 0 }
    func currentCipher() async -> BcCipher { .unencrypted }
    func setCipher(_ new: BcCipher) async {}
    func sendAndAwait(_ message: BcMessage, timeout: TimeInterval, stage: String) async throws -> BcMessage {
        sent.append(message.header.msgID)
        if silent(message.header.msgID) { throw BaichuanError.timedOut(stage: stage) }
        return Self.message(message.header.msgID)
    }

    private static func message(_ msgID: UInt32) -> BcMessage {
        BcMessage(
            header: BcHeader(
                msgID: msgID, bodyLength: 0, channelID: 0, streamType: 0, msgNum: 0,
                responseCode: 200, msgClass: BcConstants.classModernWithOffset, payloadOffset: 0
            ),
            body: Data("<AlarmEvent><status>MD</status></AlarmEvent>".utf8)
        )
    }
}
