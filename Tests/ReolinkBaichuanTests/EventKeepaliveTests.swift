import Foundation
import Testing
@testable import ReolinkBaichuan

/// The event connection must notice when the camera is gone, and must leave a
/// camera alone that only has nothing to report.
@Suite("Event connection checks", .timeLimit(.minutes(1)))
struct EventKeepaliveTests {
    private let camera = EventCamera()
    private var client: BaichuanClient {
        BaichuanClient(
            credentials: BaichuanCredentials(host: "192.0.2.30", username: "x", password: "x"), transport: camera
        )
    }

    /// Reads events until the stream ends.
    private func listen(to client: BaichuanClient, checkEvery: Duration = .milliseconds(5)) async throws -> Task<Int, Never> {
        let events = try await client.subscribeToAlarmEvents(checkEvery: checkEvery)
        return Task {
            var count = 0
            for await _ in events { count += 1 }
            return count
        }
    }

    private func wait(until condition: () async -> Bool) async {
        while !(await condition()), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
    }

    @Test("A quiet camera that answers keeps its connection, and is asked for events again")
    func quiet() async throws {
        let listening = try await listen(to: client)
        await wait { await camera.sent.count > 10 }
        #expect(await camera.sent.allSatisfy { $0 == BcMessageID.motionRequest })
        #expect(await camera.closes == 0)
        listening.cancel()
    }

    @Test("Once events come, the check no longer asks for them again")
    func pings() async throws {
        let listening = try await listen(to: client)
        await camera.push()
        await wait { await camera.sent.suffix(3) == Array(repeating: BcMessageID.ping, count: 3)[...] }
        #expect(await camera.closes == 0)
        listening.cancel()
    }

    @Test("A camera that stops answering ends the stream, so the session connects again")
    func gone() async throws {
        let listening = try await listen(to: client)
        await wait { await camera.sent.count > 3 }
        await camera.stopAnswering()
        await wait { await camera.closes > 0 }
        listening.cancel()
        #expect(await camera.closes == 1)
    }

    @Test("A camera that never answers these checks keeps its connection")
    func neverAnswers() async throws {
        await camera.stopAnswering()
        let listening = try await listen(to: client)
        await wait { await camera.sent.count > 10 }
        #expect(await camera.closes == 0)
        listening.cancel()
    }

    @Test("A camera that knows only one of the two checks keeps its connection")
    func noPing() async throws {
        await camera.stopAnswering(only: BcMessageID.ping)
        let listening = try await listen(to: client)
        await camera.push()
        await wait { await camera.sent.filter { $0 == BcMessageID.ping }.count > 5 }
        #expect(await camera.closes == 0)
        listening.cancel()
    }

    @Test("A camera that talks is not checked")
    func busy() async throws {
        let listening = try await listen(to: client, checkEvery: .milliseconds(500))
        for _ in 0..<60 {
            await camera.push()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await camera.sent == [BcMessageID.motionRequest])
        listening.cancel()
    }

    @Test("The checks end with the stream")
    func ends() async throws {
        let listening = try await listen(to: client)
        listening.cancel()
        _ = await listening.value
        try await Task.sleep(for: .milliseconds(30))
        let sent = await camera.sent.count
        try await Task.sleep(for: .milliseconds(50))
        #expect(await camera.sent.count == sent)
    }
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
