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
        // No capitals inside: they are names and brands, and worth losing "wearing a T-shirt" for.
        guard action.wholeMatch(of: /[A-Za-z][a-z ,'-]{2,79}/) != nil, !action.contains("n't") else { return nil }
        // Splits at hyphens and apostrophes too, so "woman's" is found.
        let words = action.lowercased().split { !$0.isLetter }.map(String.init)
        guard words.count <= 12, !words.contains(where: isBlocked) else { return nil }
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

    /// On the list or ending in "man" or "men", also with an "s" after it.
    /// Blocking a good sentence is fine, showing a wrong one isn't.
    private static func isBlocked(_ word: String) -> Bool {
        [word, word.hasSuffix("s") ? String(word.dropLast()) : word].contains {
            blockedWords.contains($0) || $0.hasSuffix("man") || $0.hasSuffix("men")
        }
    }

    private static let blockedWords = Set("""
        boy girl child children kid baby babies toddler infant newborn preteen tween teen teenager adult elderly old older young younger aged senior
        youth youngster schoolboy schoolgirl schoolchildren male female lady ladies guy dude lad lass sir madam he she his her him himself herself
        mother father mom dad parent son daughter husband wife wives brother sister girlfriend boyfriend uncle aunt cousin nephew niece
        grandma grandpa grandmother grandfather grandparent granny grandson granddaughter
        black white brown skin skinned asian hispanic latino latina african arab indian european caucasian american mexican chinese japanese korean
        ethnic ethnicity race
        thief thieves burglar burglary robber robbery robbing rob intruder prowler trespasser trespassing vandal thug gang suspicious suspect criminal
        steal stealing stole stolen breaking police cop officer gun weapon knife knives rifle pistol firearm armed
        package packaging parcel parceled box boxes carton envelope deliver delivered delivering delivery deliveries shipping mail courier carrier
        nothing nobody none no not cannot never without empty absent invisible missing notable unknown unclear
        """.split(whereSeparator: \.isWhitespace).map(String.init))
}
