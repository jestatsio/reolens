import CoreGraphics
import Foundation
import ImageIO
import Testing
import ReolinkAPI
import ReolinkBaichuan
import Synchronization
@testable import AppShared

/// A 1 pixel JPEG.
let jpeg: Data = {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, onePixel, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}()

@Suite("A description in time for the alert")
struct AlertDescriptionTests {
    func wait(_ reader: FakeReader, limit: Duration, jpeg: Data = jpeg) async -> AlertDescription {
        await AlertDescription.wait(
            for: jpeg, detection: .person, describer: EventDescriber(reader: reader, isOn: { true }), limit: limit
        )
    }

    @Test("an alert waits at most 3 seconds")
    func limit() {
        #expect(AlertDescription.limit == .seconds(3))
    }

    @Test("ready in time: it goes into the alert and nothing follows")
    func inTime() async {
        let description = await wait(FakeReader(), limit: .seconds(60))
        #expect(description.text == "Person standing by a door")
        #expect(description.late == nil)
    }

    @Test("not ready: the alert goes without it, and the text still arrives")
    func late() async {
        let reader = FakeReader(open: false)
        let description = await wait(reader, limit: .zero)
        #expect(description.text == nil)
        await reader.open()
        #expect(await description.late?.value == "Person standing by a door")
    }

    @Test("a broken picture or a failing model still lets the alert go")
    func failures() async {
        let failed = await wait(FakeReader(nil), limit: .seconds(60))
        #expect(failed.text == nil)
        #expect(await failed.late?.value == nil)
        #expect(await wait(FakeReader(), limit: .seconds(60), jpeg: Data("not a picture".utf8)).text == nil)
    }

    @Test("the camera name always stays")
    func body() {
        #expect(AlertDescription.body(cameraName: "Porch", description: nil) == "Porch")
        #expect(AlertDescription.body(cameraName: "Porch", description: "Person standing by a door") == "Porch\nPerson standing by a door")
    }
}

@Suite("Which alerts wait for a description", .timeLimit(.minutes(1)))
struct DescribedAlertTests {
    let porch = UUID(), receivedAt = Date()
    let saved = EventDescriptions(file: nil, isOn: { true })
    let events = MotionEventStream()

    func describe(
        _ reader: FakeReader, kind: BaichuanEvent.Kind = .ai("people"),
        jpeg: Data? = jpeg, isOn: @escaping @Sendable () -> Bool = { true }, writtenHere: Bool = true, limit: Duration = .seconds(60)
    ) async -> AlertDescription {
        await AlertDescription.of(
            BaichuanEvent(channelID: 2, kind: kind, raw: ""), jpeg: jpeg, cameraID: porch, cameraName: "Porch",
            receivedAt: receivedAt, isOn: isOn, writtenHere: writtenHere,
            describer: EventDescriber(reader: reader, isOn: { true }), saved: saved, events: events, limit: limit
        )
    }

    /// The model here would never answer, so an alert that asks it is caught.
    @Test("while off, the alert goes out at once as it always did: no model, no text, nothing that follows")
    func off() async {
        let stuck = FakeReader(open: false)
        let description = await describe(stuck, isOn: { false })
        #expect(description.text == nil)
        #expect(description.late == nil)
        #expect(await stuck.calls == 0)
        #expect(AlertDescription.body(cameraName: "Porch", description: description.textNow()) == "Porch")
    }

    @Test("nor does an alert wait without a picture, for another Mac's text, or for something that is never described")
    func nothingToWaitFor() async {
        let stuck = FakeReader(open: false)
        for description in [
            await describe(stuck, jpeg: nil),
            await describe(stuck, writtenHere: false),
            await describe(stuck, kind: .motionStart),
            await describe(stuck, kind: .ai("package")),
            await describe(stuck, kind: .ai("something new")),
        ] {
            #expect(description.text == nil)
            #expect(description.late == nil)
        }
        #expect(await stuck.calls == 0)
    }

    var expected: EventDescription {
        EventDescription(
            cameraID: porch, channel: 2, cameraName: "Porch", detection: .person, time: receivedAt, text: "Person standing by a door"
        )
    }

    @Test("ready in time, it goes into the alert and is saved with the time the event came")
    func inTime() async {
        #expect(await describe(FakeReader()).textNow() == "Person standing by a door")
        await waitUntil { await !saved.all().isEmpty }
        #expect(await saved.all() == [expected])
    }

    @Test("too late, the alert goes without it, and the text is saved once it comes")
    func late() async {
        let slow = FakeReader(open: false)
        let description = await describe(slow, limit: .zero)
        #expect(description.text == nil)
        #expect(description.late != nil)
        #expect(await saved.all().isEmpty)
        await slow.open()
        await waitUntil { await !saved.all().isEmpty }
        #expect(await saved.all() == [expected])
    }

    let marker = MotionEventStream.Event(cameraID: UUID(), channel: 9, kind: .motionStop, timestamp: .distantPast)

    @Test("the API's event stream gets each saved text once, in time or late, with the alert's camera, channel, tag and time", arguments: [false, true])
    func event(isLate: Bool) async {
        var received = await events.subscribe().makeAsyncIterator()
        let reader = FakeReader(open: !isLate)
        _ = await describe(reader, limit: isLate ? .zero : .seconds(60))
        await reader.open()
        #expect(await received.next() == .init(
            cameraID: porch, channel: 2, kind: .described(tag: "people", text: "Person standing by a door"), timestamp: receivedAt
        ))
        #expect(await saved.all() == [expected])
        await events.publish(marker)
        #expect(await received.next() == marker)
    }

    @Test("no event for a text that wasn't saved: turned off meanwhile, or the file can't be read", arguments: [false, true])
    func noEvent(isOn: Bool) async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "descriptions-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        if isOn { try Data("not JSON".utf8).write(to: file) }
        var received = await events.subscribe().makeAsyncIterator()
        await AlertDescription.save(expected, tag: "people", in: EventDescriptions(file: file, isOn: { isOn }), events: events)
        await events.publish(marker)
        #expect(await received.next() == marker)
    }

    @Test("turned off after the text was ready, the alert goes without it")
    func turnedOffMeanwhile() async {
        let isOn = Mutex(true)
        let description = await describe(FakeReader(), isOn: { isOn.withLock { $0 } })
        #expect(description.textNow() != nil)
        isOn.withLock { $0 = false }
        #expect(description.textNow() == nil)
    }
}
