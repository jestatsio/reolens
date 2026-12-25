import Foundation
import ReolinkAPI
import Testing
@testable import AppShared

/// The digest says only what the counts and saved descriptions say.
@Suite("EventSummarizer") struct EventSummarizerTests {
    let home = UUID()
    let calendar = Calendar(identifier: .gregorian)
    /// Noon here, so "a minute ago" is today in every time zone.
    let now = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000)).addingTimeInterval(12 * 3_600)
    func camera(_ name: String, channel: Int = 0, clips: Int, _ triggers: [DetectionType: Int] = [:]) -> EventSummarizer.CameraSummary {
        .init(cameraID: home, channel: channel, cameraName: name, totalClips: clips, triggers: triggers)
    }
    func digest(_ cameras: [EventSummarizer.CameraSummary], day: Date? = nil, _ descriptions: [EventDescription] = []) async -> EventSummarizer.DailyDigest {
        await EventSummarizer().summarize(day: day ?? now, perCamera: cameras, descriptions: descriptions, now: now, calendar: calendar)
    }
    func description(_ text: String, channel: Int = 0, ago: TimeInterval = 60) -> EventDescription {
        EventDescription(cameraID: home, channel: channel, cameraName: channel == 0 ? "Porch" : "Yard", detection: .person, time: now.addingTimeInterval(-ago), text: text)
    }
    @Test("counts read as English", arguments: [
        ([DetectionType.vehicle: 2, .person: 1], "3 clips today: 2 vehicles, 1 person."),
        ([.person: 2, .packageDelivery: 1], "3 clips today: 2 people, 1 package."),
        ([.motion: 3], "3 clips today: 3 motion events."),
        ([.pet: 1, .face: 2], "3 clips today: 2 faces, 1 animal."),
        ([:], "3 clips today."),
    ]) func counts(triggers: [DetectionType: Int], headline: String) async {
        let result = await digest([camera("Porch", clips: 3, triggers)])
        #expect(result.headline == headline)
        #expect(result.bulletPoints == ["Porch: 3"])
        #expect(result.source == .fallback)
    }
    @Test("it names the day it was asked about") func namesTheDay() async {
        let yesterday = now.addingTimeInterval(-86_400), earlier = now.addingTimeInterval(-5 * 86_400)
        #expect(await digest([camera("Porch", clips: 1)], day: yesterday).headline == "1 clip yesterday.")
        #expect(await digest([], day: yesterday).headline == "No activity yesterday.")
        #expect(await digest([], day: now).headline == "No activity today.")
        let date = earlier.formatted(.dateTime.month(.wide).day())
        #expect(await digest([camera("Porch", clips: 1)], day: earlier).headline == "1 clip on \(date).")
    }
    @Test("the busiest cameras come first and quiet ones are left out") func busiest() async {
        let result = await digest([camera("Garage", clips: 0), camera("Door", channel: 1, clips: 1), camera("Yard", channel: 2, clips: 5)])
        #expect(result.bulletPoints == ["Yard: 5", "Door: 1"])
    }
    @Test("descriptions replace the counts of the cameras that have them") func descriptions() async {
        let result = await digest([camera("Porch", clips: 4, [.person: 4]), camera("Yard", channel: 1, clips: 2, [.pet: 2])], [
            description("Person standing by a door", ago: 60), description("person standing by a door", ago: 90),
            description("Person walking on path", ago: 120), description("Someone else's camera", channel: 7),
            description("Yesterday", ago: 86_400),
        ])
        #expect(result.headline == "6 clips today.")
        #expect(result.bulletPoints == ["Porch: Person standing by a door. Person walking on path", "Yard: 2"])
        #expect(result.source == .foundationModels)
        #expect(EventSummarizer.lines([description("Dog walking on path", channel: 1), description("Person walking on path"), description("Person standing by a door", ago: 5)])
            == ["Porch: Person standing by a door. Person walking on path", "Yard: Dog walking on path"])
    }
}
