import CoreGraphics
import Foundation
import ImageIO
import Testing
import ReolinkAPI
@testable import AppShared

@Suite("A description in time for the alert")
struct AlertDescriptionTests {
    /// A 1 pixel JPEG.
    let jpeg: Data = {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, onePixel, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }()

    func wait(_ reader: FakeReader, limit: Duration, jpeg: Data? = nil) async -> AlertDescription {
        await AlertDescription.wait(
            for: jpeg ?? self.jpeg, detection: .person, describer: EventDescriber(reader: reader, isOn: { true }), limit: limit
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
