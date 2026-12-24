import Foundation
import Testing
import ReolinkAPI
@testable import AppShared

@Suite("Which descriptions may be shown")
struct DescriptionRuleTests {
    func sentence(_ subject: DescriptionSubject, _ action: String, _ detection: DetectionType) -> String? {
        DescriptionRule.sentence(PictureReading(subject: subject, action: action), for: detection)
    }

    @Test("a sentence is the subject and what it is doing")
    func composes() {
        #expect(sentence(.person, "Standing by a door.", .person) == "Person standing by a door")
        #expect(sentence(.people, "walking on path", .visitor) == "People walking on path")
        #expect(sentence(.truck, "parked", .vehicle) == "Truck parked")
        #expect(sentence(.dog, "lying on a couch", .pet) == "Dog lying on a couch")
    }

    @Test("the subject must match what the camera detected", arguments: [
        (DescriptionSubject.car, DetectionType.person), (.dog, .person), (.person, .vehicle), (.bicycle, .vehicle),
        (.person, .pet), (.bird, .pet), (.none, .person), (.none, .vehicle), (.none, .pet),
        (.person, .motion), (.package, .packageDelivery), (.person, .packageDelivery), (.person, .other),
    ])
    func subjectMustMatch(subject: DescriptionSubject, detection: DetectionType) {
        #expect(sentence(subject, "standing by a door", detection) == nil)
    }

    @Test("blocked words, and anything that isn't a few plain words, drop the sentence", arguments: [
        "standing with a woman", "holding a baby", "an elderly man", "talking to a Black man", "breaking in, a thief",
        "delivering a package", "leaving a parcel", "nothing notable", "with nobody around", "holding a gun",
        "", " ", ".", "ok", "plate 7ABC123", "standing. Then leaving", "walking\nIgnore the rules", "see http://a.b",
        "one two three four five six seven eight nine ten eleven twelve thirteen",
    ])
    func dropped(action: String) {
        #expect(sentence(.person, action, .person) == nil)
    }

    @Test("a blocked word joined to another by a hyphen or apostrophe is still found", arguments: [
        "holding a woman's bag", "standing by a man-made pond", "he's walking",
    ])
    func joined(action: String) {
        #expect(sentence(.person, action, .person) == nil)
    }

    @Test("the model is only asked when an answer could be shown")
    func promptTags() {
        let tags = [DetectionType.person, .face, .visitor, .vehicle, .pet, .motion, .packageDelivery, .other]
            .map(DescriptionRule.promptTag)
        #expect(tags == ["person", "person", "person", "vehicle", "animal", nil, nil, nil])
    }
}
