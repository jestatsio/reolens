import CoreGraphics
import Foundation
import Synchronization
import Testing
import ReolinkAPI
@testable import AppShared

/// Answers only when told to, and counts how many calls run at once.
/// It ignores cancellation, like a stuck model would.
actor FakeReader: PictureReader {
    struct Failed: Error {}

    private(set) var calls = 0, mostAtOnce = 0
    private(set) var tags: [String] = []
    private var running = 0, isOpen: Bool
    private var held: [CheckedContinuation<Void, Never>] = []
    private let answer: PictureReading?

    init(_ answer: PictureReading? = PictureReading(subject: .person, action: "standing by a door"), open: Bool = true) {
        self.answer = answer
        isOpen = open
    }

    func read(_ picture: CGImage, tag: String) async throws -> PictureReading {
        calls += 1
        tags.append(tag)
        running += 1
        mostAtOnce = max(mostAtOnce, running)
        if !isOpen { await withCheckedContinuation { held.append($0) } }
        running -= 1
        guard let answer else { throw Failed() }
        return answer
    }

    func open() {
        isOpen = true
        held.forEach { $0.resume() }
        held = []
    }

    func waitUntilCalled() async { while calls == 0 { await Task.yield() } }
}

/// Works until it is canceled. Its streams end when it starts and when it stops.
struct EndlessReader: PictureReader {
    let started = AsyncStream<Void>.makeStream(), stopped = AsyncStream<Void>.makeStream()

    func read(_ picture: CGImage, tag: String) async throws -> PictureReading {
        started.continuation.finish()
        defer { stopped.continuation.finish() }
        while true { try await Task.sleep(for: .seconds(3600)) }
    }
}

let onePixel = CGContext(
    data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
)!.makeImage()!

@Suite("Describing pictures", .timeLimit(.minutes(1)))
struct EventDescriberTests {
    @Test("off, or nothing that could be shown: the model isn't asked")
    func notAsked() async {
        let reader = FakeReader()
        #expect(await EventDescriber(reader: reader, isOn: { false }).sentence(for: onePixel, detection: .person) == nil)
        #expect(await EventDescriber(reader: reader, isOn: { true }).sentence(for: onePixel, detection: .motion) == nil)
        #expect(await reader.calls == 0)
    }

    @Test("an error, a refusal or a stuck call means no sentence, and the next picture still gets its turn")
    func failures() async {
        for reader in [FakeReader(nil), FakeReader(open: false)] {
            let describer = EventDescriber(reader: reader, isOn: { true }, callLimit: .zero)
            for _ in 0..<2 { #expect(await describer.sentence(for: onePixel, detection: .person) == nil) }
        }
    }

    @Test("turned off while the model is working: no sentence")
    func turnedOffMeanwhile() async {
        let isOn = Mutex(true), reader = FakeReader(open: false)
        let describer = EventDescriber(reader: reader, isOn: { isOn.withLock { $0 } })
        async let sentence = describer.sentence(for: onePixel, detection: .person)
        await reader.waitUntilCalled()
        isOn.withLock { $0 = false }
        await reader.open()
        #expect(await sentence == nil)
    }

    @Test("one picture at a time, a few wait, the rest are refused")
    func queue() async {
        let reader = FakeReader(open: false)
        let describer = EventDescriber(reader: reader, isOn: { true }, waitingLimit: 2)
        let sentences = await withTaskGroup(of: String?.self) { group in
            for _ in 0..<5 { group.addTask { await describer.sentence(for: onePixel, detection: .person) } }
            var results: [String?] = []
            for await refused in group.prefix(2) { results.append(refused) }   // two can't wait
            await reader.open()
            for await sentence in group { results.append(sentence) }
            return results
        }
        #expect(sentences == [nil, nil] + Array(repeating: "Person standing by a door", count: 3))
        #expect(await reader.calls == 3)
        #expect(await reader.mostAtOnce == 1)
    }

    @Test("waiting pictures are read in the order they came")
    func order() async {
        let reader = FakeReader(open: false)
        let describer = EventDescriber(reader: reader, isOn: { true })
        await withTaskGroup(of: Void.self) { group in
            group.addTask { _ = await describer.sentence(for: onePixel, detection: .person) }
            await reader.waitUntilCalled()
            for (count, detection) in [(1, DetectionType.vehicle), (2, .pet), (3, .visitor)] {
                group.addTask { _ = await describer.sentence(for: onePixel, detection: detection) }
                while await describer.waiting.count < count { await Task.yield() }
            }
            await reader.open()
        }
        #expect(await reader.tags == ["person", "vehicle", "animal", "person"])
    }

    @Test("turned off while a picture waits: it never reaches the model")
    func turnedOffWhileWaiting() async {
        let isOn = Mutex(true), reader = FakeReader(open: false)
        let describer = EventDescriber(reader: reader, isOn: { isOn.withLock { $0 } })
        async let first = describer.sentence(for: onePixel, detection: .person)
        await reader.waitUntilCalled()
        async let second = describer.sentence(for: onePixel, detection: .person)
        while await describer.waiting.isEmpty { await Task.yield() }
        isOn.withLock { $0 = false }
        await reader.open()
        #expect(await [first, second] == [nil, nil])
        #expect(await reader.calls == 1)
    }

    @Test("a canceled picture gives up")
    func canceled() async {
        let reader = FakeReader(open: false)
        let describer = EventDescriber(reader: reader, isOn: { true })
        let work = Task { await describer.sentence(for: onePixel, detection: .person) }
        await reader.waitUntilCalled()
        work.cancel()
        #expect(await work.value == nil)
    }

    @Test("giving up, at the limit or when canceled, also cancels the model call")
    func cancelsTheCall() async {
        let slow = EndlessReader()
        #expect(await EventDescriber(reader: slow, isOn: { true }, callLimit: .zero).sentence(for: onePixel, detection: .person) == nil)
        for await _ in slow.stopped.stream {}

        let unwanted = EndlessReader()
        let work = Task { await EventDescriber(reader: unwanted, isOn: { true }).sentence(for: onePixel, detection: .person) }
        for await _ in unwanted.started.stream {}
        work.cancel()
        #expect(await work.value == nil)
        for await _ in unwanted.stopped.stream {}
    }

    @Test("a canceled call that never ends doesn't hold up the next picture")
    func nextAfterCanceled() async {
        let reader = FakeReader(open: false)
        let describer = EventDescriber(reader: reader, isOn: { true })
        let stuck = Task { await describer.sentence(for: onePixel, detection: .person) }
        await reader.waitUntilCalled()
        async let next = describer.sentence(for: onePixel, detection: .person)
        while await describer.waiting.isEmpty { await Task.yield() }
        stuck.cancel()
        while await reader.calls < 2 { await Task.yield() }   // the first call is still held
        await reader.open()
        #expect(await next == "Person standing by a door")
    }

    @Test("a picture canceled while it waits leaves the line, and the others keep their turn")
    func canceledWhileWaiting() async {
        let reader = FakeReader(open: false)
        let describer = EventDescriber(reader: reader, isOn: { true }, waitingLimit: 1)
        async let first = describer.sentence(for: onePixel, detection: .person)
        await reader.waitUntilCalled()
        let waiting = Task { await describer.sentence(for: onePixel, detection: .pet) }
        while await describer.waiting.isEmpty { await Task.yield() }
        waiting.cancel()
        #expect(await waiting.value == nil)
        async let last = describer.sentence(for: onePixel, detection: .visitor)
        while await describer.waiting.isEmpty { await Task.yield() }
        await reader.open()
        #expect(await [first, last] == ["Person standing by a door", "Person standing by a door"])
        #expect(await reader.tags == ["person", "person"])
        #expect(await reader.mostAtOnce == 1)
    }

    @Test("the wait ends at its limit, and the work goes on")
    func deadline() async {
        let reader = FakeReader(open: false)
        let work = Task { (try? await reader.read(onePixel, tag: "person"))?.action }
        #expect(await Deadline.value(of: work, within: .zero) == nil)
        await reader.open()
        #expect(await Deadline.value(of: work, within: .seconds(60)) == "standing by a door")
    }
}
