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

    @Test("sex and age, looks, accusations, weapons and deliveries drop the sentence", arguments: [
        "standing with two toddlers", "walking with a grandmother", "with dark skin", "wearing a Mexican hat",
        "trespassing on the lawn", "talking to a police officer", "carrying knives", "talking to the mailman", "holding a box",
    ])
    func groups(action: String) {
        #expect(sentence(.person, action, .person) == nil)
    }

    @Test("blocked words in another spelling, and names, drop the sentence", arguments: [
        "isn't visible", "can't be seen", "cannot be seen", "standing without moving",
        "talking to a policeman", "standing with a deliveryman", "standing with firemen",
        "with two sisters", "carrying rifles", "holding a womans bag", "holding a policemans hat",
        "talking to John Smith", "wearing an Amazon vest", "wearing a German shirt",
        "walking with a niece", "opening an envelope", "trying to rob a store",
    ])
    func otherSpellings(action: String) {
        #expect(sentence(.person, action, .person) == nil)
    }

    /// Every sentence judged right in docs/0.11.0-ai-measurement.md whose
    /// subject matches the detection.
    @Test("the sentences that were measured as right may be shown", arguments: [
        (DetectionType.person, """
            Person bending over / Person riding a skateboard / Person running / Person leaning over railing / \
            Person standing with skateboard / Person sitting on a chair / Person skateboarding over a ramp / People making pizza / \
            Person holding a carrot and a drink / Person walking past a wall / Person walking on path / Person sitting at a table / \
            Person standing by a tree / Person standing by a table / Person sitting on skateboard / People sitting under umbrella / \
            Person holding a bat / Person riding skateboard / Person standing on grass / People holding doughnuts / \
            People sitting and eating / Person standing in a garden / Person standing by a bicycle / Person sitting on a bench / \
            Person eating apple / Person skateboarding in air / Person eating a snack / Person skate on concrete / \
            Person holding a kite / Person lying on ground / Person holding umbrella in forest / People sitting and looking at phones / \
            People standing in a field / People walking in snow / People standing together under umbrella / Person riding a motorcycle / \
            People sitting on ground / Person talking on phone / Person sitting on a curb / People sitting under a tent / \
            Person holding umbrella / People walking in the rain / Person walking / Person standing next to a motorcycle / \
            Person standing on a skateboard / Person standing on wet sidewalk / Person sitting on a device / \
            Person holding up a bunch of carrots / People standing by a motorcycle / Person skateboarding / \
            Person leaning over a railing / People sitting under an umbrella / Person sitting and drawing / \
            Person standing with umbrella / Person standing on skateboard / People sitting on motorcycle
            """),
        (DetectionType.vehicle, """
            Truck moving on road / Car moving on street / Truck driving on road / Car parked on street / Car parked in a lot / \
            Truck parked on road / Truck parked in lot / Truck parked in a lot / Truck parked in desert / Truck parked on grass / \
            Car parked on road / Bus moving on road / Car parked behind fence / Car parked in parking lot / Truck parked near sign / \
            Truck parked on street / Truck parked on a dirt surface / Bus parked on street / Motorcycle parked on pavement / \
            Motorcycle parked on road / Motorcycle riding on road / Motorcycle riding on street / Motorcycle moving on road / \
            Car parked on pavement / Car parked near sign / Car parked near signs
            """),
        (DetectionType.pet, """
            Dog walking on dirt / Cat sitting on ground / Dog holding a toy / Dog sniffing fire hydrant / Dog looking up / \
            Cat sitting on a wooden surface / Cat sitting on a surface / Dog standing on grass / Cat looking up / Cat sitting on leaves / \
            Dog sitting on a porch / Dog walking on brick / Dog running on dirt / Dog running on grass / \
            Cat sitting on a concrete surface / Cat lying on the ground / Dog playing on grass / Dog looking to the side / \
            Cat standing on grass / Dog sitting in bike basket / Cat sitting by a window / Dog sitting on steps / \
            Cat looking at a mirror / Dog walking on path / Cat sitting on wood
            """),
    ])
    func measured(detection: DetectionType, sentences: String) throws {
        for expected in sentences.components(separatedBy: " / ") {
            let words = expected.split(separator: " ", maxSplits: 1)
            let subject = try #require(DescriptionSubject(rawValue: words[0].lowercased()))
            #expect(sentence(subject, String(words[1]), detection) == expected)
        }
    }

    @Test("the model is only asked when an answer could be shown")
    func promptTags() {
        let tags = [DetectionType.person, .face, .visitor, .vehicle, .pet, .motion, .packageDelivery, .other]
            .map(DescriptionRule.promptTag)
        #expect(tags == ["person", "person", "person", "vehicle", "animal", nil, nil, nil])
    }
}
