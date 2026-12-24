import Foundation
import ReolinkAPI

/// What the model says is in a picture.
public enum DescriptionSubject: String, Sendable, CaseIterable {
    case person, people, car, truck, bus, motorcycle, bicycle, dog, cat, bird, package, none
}

/// The model's answer about one picture, before `DescriptionRule` has seen it.
public struct PictureReading: Sendable, Equatable {
    public var subject: DescriptionSubject
    public var action: String

    public init(subject: DescriptionSubject, action: String) {
        self.subject = subject
        self.action = action
    }
}

/// The only place that decides whether the model's answer may be shown.
public enum DescriptionRule {
    /// The word for the camera's detection in the prompt. Nil means no
    /// answer could be shown, so don't ask the model.
    public static func promptTag(for detection: DetectionType) -> String? {
        allowed(for: detection)?.tag
    }

    /// The sentence to show, or nil. The subject must match what the
    /// camera detected, and the action must be a few plain words with
    /// nothing about age, sex, ethnicity, identity, crime or deliveries.
    public static func sentence(_ reading: PictureReading, for detection: DetectionType) -> String? {
        guard let allowed = allowed(for: detection), allowed.subjects.contains(reading.subject) else { return nil }
        let action = reading.action.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        guard action.wholeMatch(of: /[A-Za-z][A-Za-z ,'-]{2,79}/) != nil else { return nil }
        // Splits at hyphens and apostrophes too, so "woman's" is found.
        let words = action.lowercased().split { !$0.isLetter }.map(String.init)
        guard words.count <= 12, blockedWords.isDisjoint(with: words) else { return nil }
        return "\(reading.subject.rawValue.capitalized) \(action.prefix(1).lowercased())\(action.dropFirst())"
    }

    private static func allowed(for detection: DetectionType) -> (tag: String, subjects: Set<DescriptionSubject>)? {
        switch detection {
        case .person, .face, .visitor: ("person", [.person, .people])
        case .vehicle: ("vehicle", [.car, .truck, .bus, .motorcycle])
        case .pet: ("animal", [.dog, .cat])
        case .motion, .packageDelivery, .other: nil
        }
    }

    /// Whole words. Blocking a good sentence is fine, showing a wrong one isn't.
    private static let blockedWords = Set("""
        man men woman women boy boys girl girls child children kid kids baby babies toddler infant teen teens teenager teenagers adult adults
        elderly old older young younger senior male female lady ladies gentleman guy guys mother father mom dad son daughter husband wife he she
        his her hers him himself herself black white brown asian hispanic latino latina african arab indian european caucasian thief thieves
        burglar robber intruder suspicious suspect criminal stealing gun weapon knife package packages parcel parcels deliver delivers delivered
        delivering delivery deliveries courier postman nothing nobody none no not empty notable unknown unclear
        males females gentlemen dude dudes lad lass sir madam infants toddlers newborn preteen tween aged seniors youth youths youngster
        youngsters schoolboy schoolgirl schoolchildren grandma grandpa grandmother grandfather grandparent grandparents granny parent parents
        brother sister sons daughters wives husbands girlfriend boyfriend mothers fathers moms dads
        skinned skin blacks whites asians hispanics arabs indians africans europeans american americans mexican chinese japanese korean
        ethnic ethnicity race
        thug gang prowler intruders burglars robbers robbery robbing burglary steals stole stolen suspects criminals trespasser trespassing
        vandal breaking police cop officer
        guns knives weapons rifle pistol firearm armed
        mailman mailwoman mail carrier couriers postwoman box boxes parceled
        """.split(whereSeparator: \.isWhitespace).map(String.init))
}
