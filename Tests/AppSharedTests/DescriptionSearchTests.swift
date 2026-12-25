import Foundation
import ReolinkAPI
import Testing
@testable import AppShared

@Suite("Searching descriptions") struct DescriptionSearchTests {
    /// Noon here, so "a minute ago" is today in every time zone.
    let now = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000)).addingTimeInterval(12 * 3_600)
    @Test("every word that means something must be there", arguments: [
        ("couch", ["Dog lying on a couch"]), ("dogs on the couch", ["Dog lying on a couch"]), ("trucks", ["Truck parked by a tree"]),
        ("dog tree", []), ("umbrella", []), ("", []), ("the", []), ("yesterday", []),
        ("truck today", ["Truck parked by a tree"]), ("dog today", []), ("dog yesterday", ["Dog lying on a couch"]),
        ("dog in the back yard", ["Dog lying on a couch"]), ("dog at the front door", []),
        ("person front door", ["Person standing by a door"]), ("front door", []), ("standing by a door", ["Person standing by a door"]),
    ]) func words(prompt: String, expected: [String]) {
        func saved(_ camera: String, _ detection: DetectionType, ago: TimeInterval, _ text: String) -> EventDescription {
            EventDescription(cameraID: UUID(), channel: 0, cameraName: camera, detection: detection, time: now.addingTimeInterval(-ago), text: text)
        }
        let descriptions = [
            saved("Back Yard", .pet, ago: 90_000, "Dog lying on a couch"), saved("Driveway", .vehicle, ago: 60, "Truck parked by a tree"),
            saved("Front Door", .person, ago: 120, "Person standing by a door"),
        ]
        #expect(RecordingNLSearcher().matches(prompt: prompt, in: descriptions, now: now).map(\.text) == expected)
    }
}
