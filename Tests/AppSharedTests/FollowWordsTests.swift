import Foundation
import ReolinkAPI
import Testing
@testable import AppShared

extension FollowSample {
    @Suite struct FollowWordsTests {
        @Test("no answer, no motion and no times are three different things")
        func empty() {
            let hour = file("a", 0, 3600), loading = FollowRow(camera: door), failed = FollowRow(camera: door, state: .failed)
            let quiet = FollowRow(camera: drive, state: .ready), noTimes = FollowRow(camera: yard, state: .ready, files: [hour])
            let moving = FollowRow(camera: yard, state: .ready, files: [hour], spans: [span(yard, 0, 20)])
            #expect(FollowWords.empty([loading, quiet]) == .looking(answered: 1, of: 2))
            #expect(FollowWords.empty([failed, failed]) == .noAnswer)
            #expect(FollowWords.empty([failed, quiet]) == .noMotion)
            #expect(FollowWords.empty([quiet, noTimes]) == .noTimes)
            #expect(FollowWords.empty([loading, moving]) == nil)
        }

        @Test("a jump is spoken as camera, what was seen, time")
        func spoken() {
            func stop(_ kinds: [DetectionType]?) -> FollowStop {
                let clip = file("a", 0, 60)
                return FollowStop(camera: drive, file: clip, from: ten, until: ten + 60, span: kinds.map {
                    MotionSpan(camera: drive, file: clip, start: ten, end: ten + 60, detections: $0)
                })
            }
            let time = ten.formatted(date: .omitted, time: .shortened)
            #expect(FollowWords.spoken(stop([.person])) == "Driveway, Person, \(time)")
            #expect(FollowWords.spoken(stop([])) == "Driveway, Motion, \(time)")
            #expect(FollowWords.spoken(stop(nil)) == "Driveway, \(time)")
        }
    }

    @Suite struct FollowWindowTests {
        @Test("a row knows when its files are from, also after they change")
        func recorded() {
            var row = FollowRow(camera: door, files: [file("a", 0, 60), file("empty", 90, 90)])
            #expect(row.recorded == [DateInterval(start: ten, end: ten + 60)])
            row.files = [file("b", 100, 130)]
            #expect(row.recorded == [DateInterval(start: ten + 100, end: ten + 130)])
        }

        @Test("the time is in the middle, except at the ends of the day")
        func range() {
            #expect(FollowWindow.hour.range(around: ten, in: day) == DateInterval(start: ten - 1800, end: ten + 1800))
            #expect(FollowWindow.hour.range(around: day.start + 60, in: day).start == day.start)
            #expect(FollowWindow.tenMinutes.range(around: day.end, in: day).end == day.end)
            // The clocks change.
            for hours in [23.0, 25.0] {
                let odd = DateInterval(start: day.start, duration: hours * 3600)
                #expect(FollowWindow.day.range(around: ten, in: odd) == odd)
            }
        }

        @Test("a tap close to motion goes to its start, any other to that second")
        func tap() {
            let range = DateInterval(start: ten, duration: 1000), spans = [span(door, 500, 600)]
            let times = [0.49, 0.55, 0.2, 1.4].map { FollowWindow.time(at: $0, in: range, near: spans).timeIntervalSince(ten) }
            #expect(times == [500, 550, 200, 1000])
        }
    }
}
