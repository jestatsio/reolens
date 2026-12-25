import CoreGraphics
import Foundation
import ReolinkAPI
import Testing
@testable import AppShared

@Suite("Describing an opened clip") struct ClipDescriptionTests {
    /// Runs one clip and returns the text, and how many pictures were taken from it.
    @MainActor
    func run(_ detections: [DetectionType], _ reader: FakeReader = FakeReader(), missing: Set<Double> = []) async -> (text: String?, positions: [Double]) {
        var positions: [Double] = []
        let result = await ClipDescription.sentence(detections: detections, describer: EventDescriber(reader: reader, isOn: { true })) {
            positions.append($0)
            return missing.contains($0) ? nil : onePixel
        }
        return (result?.text, positions)
    }
    @Test("it stops at the first sentence it may show") func stopsEarly() async {
        let first = await run([.motion, .person])
        #expect(first.text == "Person standing by a door")
        #expect(first.positions == [0.2])
        let second = await run([.person], missing: [0.2])
        #expect(second.text == "Person standing by a door")
        #expect(second.positions == [0.2, 0.5])
    }
    @Test("three pictures at most, and no sentence that doesn't match the detection") func atMostThree() async {
        let result = await run([.vehicle])
        #expect(result.text == nil)
        #expect(result.positions == [0.2, 0.5, 0.8])
    }
    @Test("clips with nothing to describe aren't touched", arguments: [[], [DetectionType.motion], [.packageDelivery, .other]])
    func nothingToDescribe(detections: [DetectionType]) async { #expect(await run(detections).positions.isEmpty) }
}
