import Foundation
import Testing
import ReolinkAPI
import ReolinkBaichuan
@testable import AppShared

/// Times are seconds after 10:00:00 on a fixed day.
enum FollowSample {
    static let day = Calendar.current.dateInterval(of: .day, for: Date(timeIntervalSince1970: 1_750_000_000))!
    static let ten = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: day.start)!
    static let hub = UUID(), door = camera(0, "Front Door"), drive = camera(1, "Driveway"), yard = camera(2, "Backyard")

    static func camera(_ channel: Int, _ name: String) -> CameraFilterBar.CameraChannelKey {
        .init(deviceID: hub, channel: channel, label: name)
    }

    static func file(_ name: String, _ from: TimeInterval, _ to: TimeInterval, trigger: Int = 0) -> SearchFile {
        func time(_ seconds: TimeInterval) -> String {
            String(decoding: try! JSONEncoder().encode(ReolinkTime(date: ten + seconds)), as: UTF8.self)
        }
        let json = #"{"name":"\#(name)","trigger":\#(trigger),"StartTime":\#(time(from)),"EndTime":\#(time(to))}"#
        return try! JSONDecoder().decode(SearchFile.self, from: Data(json.utf8))
    }

    static func alarm(_ name: String, _ from: TimeInterval, _ to: TimeInterval, _ type: String = "md, people") -> BaichuanAlarmVideoFile {
        .init(fileName: name, startTime: ReolinkTime(date: ten + from), endTime: ReolinkTime(date: ten + to), alarmType: type)
    }

    static func span(_ camera: CameraFilterBar.CameraChannelKey, _ from: TimeInterval, _ to: TimeInterval) -> MotionSpan {
        MotionSpan(camera: camera, file: file("\(camera.label)-\(Int(from))", from, to),
                   start: ten + from, end: ten + to, detections: [])
    }
}

private func range(_ span: MotionSpan) -> ClosedRange<Int> {
    Int(span.start.timeIntervalSince(FollowSample.ten).rounded())...Int(span.end.timeIntervalSince(FollowSample.ten).rounded())
}

extension FollowSample {
    @Suite struct MotionTimesTests {
        private func spans(
            _ files: [SearchFile],
            alarms: [BaichuanAlarmVideoFile] = [],
            alerts: [MotionTimes.Alert] = [],
            day: DateInterval = FollowSample.day
        ) -> [ClosedRange<Int>] {
            MotionTimes.spans(files: files, alarms: alarms, alerts: alerts, camera: door, in: day).map(range)
        }

        @Test func clips() {
            #expect(spans([file("b", 100, 130, trigger: 2), file("a", 0, 20)]) == [0...20, 100...130])
        }

        @Test func continuous() {
            let found = MotionTimes.spans(files: [file("hour", 0, 3600, trigger: 3)], alarms: [alarm("hour", 600, 620),
                alarm("hour", 624, 640, "vehicle"), alarm("hour", 1800, 1830)], alerts: [], camera: door, in: day)
            #expect(found.map(range) == [600...640, 1800...1830])
            #expect(found.first?.detections == [.motion, .person, .vehicle])
        }

        @Test func otherName() {
            #expect(spans([file("sub", 0, 3600)], alarms: [alarm("main", 600, 620)]) == [600...620])
        }

        @Test func wholeFileAlarm() {
            let hour = file("hour", 0, 3600), whole = [alarm("hour", 0, 3600)]
            #expect(spans([hour], alarms: whole) == [])
            #expect(spans([hour], alarms: whole, alerts: [.init(time: ten + 900, detection: .person)]) == [895...925])
        }

        @Test func shortContinuousFiles() {
            let files = (0..<12).map { file("f\($0)", Double($0) * 300, Double($0 + 1) * 300) }
            #expect(spans(files) == [])
            #expect(spans(files, alarms: [alarm("f1", 400, 420)]) == [400...420])
            #expect(spans(files, alerts: [.init(time: ten + 310, detection: nil)]) == [305...335])
            // Two clips in a row are still clips.
            #expect(spans(Array(files.prefix(2))) == [0...300, 300...600])
        }

        @Test func alarmOverTwoFiles() {
            #expect(spans([file("a", 0, 1800), file("b", 1800, 3600)], alarms: [alarm("a", 1790, 1815)])
                    == [1790...1800, 1800...1815])
        }

        @Test func shortAlert() {
            #expect(spans([file("a", 0, 1800)], alarms: [alarm("a", 50, 50)]) == [50...53])
            #expect(spans([file("a", 0, 1800)], alarms: [alarm("a", 1799, 1800)]) == [1797...1800])
            #expect(spans([file("a", 0, 1)]) == [0...1])
        }

        @Test func midnight() {
            let end = day.end.timeIntervalSince(ten), late = file("late", end - 40, end + 20)
            #expect(spans([late]) == [Int(end) - 40...Int(end)])
            #expect(spans([late], day: Calendar.current.dateInterval(of: .day, for: day.end)!) == [Int(end)...Int(end) + 20])
        }

        @Test func oddFiles() {
            #expect(spans([file("x", 50, 40), file("a", 0, 20), file("a", 0, 20)]) == [0...20])
        }

        @Test func gapsInRoundTheClock() {
            let files = (0..<12).map { file("f\($0)", Double($0) * 300, Double($0) * 300 + 296) }
            #expect(spans(files) == [])
        }

        @Test func labelsInLongRuns() {
            var files = (0..<12).map { file("f\($0)", Double($0) * 300, Double($0 + 1) * 300) }
            files[4] = file("f4", 1200, 1500, trigger: 2)
            #expect(spans(files) == [1200...1500])
            #expect(spans([file("hour", 0, 3600, trigger: 2)]) == [])
        }

        @Test func longRecordingCutByMidnight() {
            let start = day.start.timeIntervalSince(ten)
            #expect(spans([file("night", start - 3300, start + 300, trigger: 2)]) == [])
        }

        @Test func clipsKeepToTheirAlarms() {
            let clip = [file("a", 100, 160)]
            #expect(spans(clip, alarms: [alarm("a", 110, 120)]) == [110...120])
            #expect(spans(clip, alerts: [.init(time: ten + 130, detection: .person)]) == [100...160])
        }

        @Test func alertOverTwoFiles() {
            let files = [file("a", 0, 1800), file("b", 1800, 3600)]
            #expect(spans(files, alerts: [.init(time: ten + 1798, detection: nil)]) == [1793...1800, 1800...1823])
        }

        @Test func edgesOfAlarms() {
            let hour = [file("hour", 0, 3600)]
            #expect(spans(hour, alarms: [alarm("hour", 0, 0)]) == [0...3])
            #expect(spans(hour, alarms: [alarm("hour", 1, 3599)]) == [])
            #expect(spans(hour, alarms: [alarm("hour", 600, 640), alarm("hour", 610, 620)]) == [600...640])
            #expect(spans(hour, alarms: [alarm("hour", 600, 620), alarm("hour", 625, 630)]) == [600...630])
        }

        @Test func longEntries() {
            // The other stream's files start and end a few seconds apart.
            let files = [file("s1", 0, 3600), file("s2", 3600, 7200)]
            #expect(spans(files, alarms: [alarm("m1", 3, 3603), alarm("m2", 3603, 7203)]) == [])
            #expect(spans([file("hour", 0, 3600)], alarms: [alarm("hour", 600, 1320)]) == [])
        }

        @Test func longRecordingOverMidnight() {
            let end = day.end.timeIntervalSince(ten), next = Calendar.current.dateInterval(of: .day, for: day.end)!
            #expect(spans([file("h", end - 3600, end + 20)], alarms: [alarm("h", end - 10, end + 20)], day: next)
                    == [Int(end)...Int(end) + 20])
            // An entry that ends at midnight has nothing on the new day.
            #expect(spans([file("h", end - 3600, end + 600)], alarms: [alarm("h", end - 60, end)], day: next) == [])
        }

        @Test func mostOfTheDayRecordedIsNotClips() {
            let start = day.start.timeIntervalSince(ten)
            let soFar = DateInterval(start: day.start, duration: 540)
            #expect(spans([file("a", start, start + 300), file("b", start + 300, start + 600)], day: soFar) == [])
            // Gaps that make every file a run of its own.
            let gappy = (0..<200).map { file("g\($0)", start + Double($0) * 300, start + Double($0) * 300 + 294) }
            #expect(spans(gappy) == [])
        }

        @Test func overlappingFilesCountOnce() {
            let short = DateInterval(start: ten, duration: 1000)
            #expect(spans([file("a", 0, 400), file("b", 0, 400)], day: short) == [0...400, 0...400])
            // What lies after the end of the day, such as now, isn't recorded yet.
            #expect(spans([file("a", 0, 100), file("c", 900, 1400)], day: short) == [0...100, 900...1000])
        }

        @Test func aMomentOfTheNeighborDoesNotCount() {
            var files = (0..<12).map { file("f\($0)", Double($0) * 300, Double($0 + 1) * 300) }
            files[4] = file("f4", 1200, 1500, trigger: 2)
            #expect(spans(files, alerts: [.init(time: ten + 1503, detection: nil)]) == [1200...1500, 1500...1528])
            #expect(spans([file("a", 0, 31)], alarms: [alarm("b", 30, 60)]) == [0...31])
        }

        @Test func saysWhatToPlay() {
            let found = MotionTimes.spans(files: [file("a", 0, 20, trigger: 2), file("b", 22, 40)], alarms: [], alerts: [],
                                          camera: drive, in: day)
            #expect(found.map(\.file.name) == ["a", "b"] && found.allSatisfy { $0.camera == drive })
            #expect(found.map(\.detections) == [[.person], []])
            let hour = MotionTimes.spans(files: [file("hour", 0, 3600)], alarms: [], alerts: [
                .init(time: ten + 100, detection: .pet), .init(time: ten + 136, detection: nil),
            ], camera: door, in: day)
            #expect(hour.map(\.detections) == [[.pet], []])
            // In round-the-clock recording a labeled file keeps its label, and alarm times beat alerts.
            let run = [file("x", 0, 500, trigger: 2), file("y", 500, 1000)]
            #expect(MotionTimes.spans(files: run, alarms: [], alerts: [], camera: door, in: day).map(\.detections) == [[.person]])
            #expect(spans([file("hour", 0, 3600)], alarms: [alarm("hour", 600, 620)], alerts: [.init(time: ten + 900, detection: nil)])
                    == [600...620])
            let same = MotionTimes.spans(files: [file("a", 0, 20)], alarms: [], alerts: [], camera: door, in: day)
            #expect(Set((found + hour + same).map(\.id)).count == 5)
        }
    }

    @Suite struct FollowOrderTests {
        private func next(
            after camera: CameraFilterBar.CameraChannelKey?,
            at time: TimeInterval,
            _ rows: [[MotionSpan]],
            without skipped: Set<MotionSpan.ID> = []
        ) -> MotionSpan? {
            FollowOrder.next(after: camera, at: ten + time, in: FollowOrder.sorted(rows), without: skipped)
        }

        private func walk(_ rows: [[MotionSpan]], from: TimeInterval = 0) -> [String] {
            var time = from, camera: CameraFilterBar.CameraChannelKey?, seen: [String] = []
            while let span = next(after: camera, at: time, rows) {
                let shown = range(span)
                seen.append("\(span.camera.label) \(max(Int(time), shown.lowerBound))-\(shown.upperBound)")
                (camera, time) = (span.camera, TimeInterval(shown.upperBound))
            }
            return seen
        }

        @Test func threeCameras() {
            #expect(walk([[span(door, 100, 120)], [span(drive, 0, 20)], [span(yard, 400, 420)]])
                    == ["Driveway 0-20", "Front Door 100-120", "Backyard 400-420"])
        }

        @Test func overlap() {
            #expect(walk([[span(door, 0, 20)], [span(drive, 10, 30)], [span(yard, 15, 40)]])
                    == ["Front Door 0-20", "Driveway 20-30", "Backyard 30-40"])
        }

        @Test func missed() {
            #expect(walk([[span(door, 0, 20)], [span(drive, 5, 15)], [span(yard, 10, 21)]]) == ["Front Door 0-20"])
            #expect(walk([[span(door, 0, 20)], [span(yard, 10, 22)]]) == ["Front Door 0-20", "Backyard 20-22"])
        }

        @Test func tie() {
            for (first, second) in [(yard, door), (door, yard)] {
                #expect(next(after: nil, at: 0, [[span(first, 5, 20)], [span(second, 5, 20)]])?.camera == first)
            }
        }

        @Test func backToBack() {
            #expect(walk([[span(drive, 10, 60)], [span(door, 0, 20), span(door, 24, 40)]])
                    == ["Front Door 0-20", "Front Door 24-40", "Driveway 40-60"])
            #expect(walk([[span(drive, 10, 60)], [span(door, 0, 20), span(door, 26, 40)]])
                    == ["Front Door 0-20", "Driveway 20-60"])
            #expect(walk([[span(drive, 10, 60)], [span(door, 0, 20), span(door, 25, 40)]])
                    == ["Front Door 0-20", "Front Door 25-40", "Driveway 40-60"])
        }

        @Test func sameCamera() {
            let other = CameraFilterBar.CameraChannelKey(deviceID: UUID(), channel: 0, label: "Garage")
            func after20(_ rows: [[MotionSpan]], without: Set<MotionSpan.ID> = []) -> String? {
                next(after: door, at: 20, rows, without: without)?.file.name
            }
            #expect(after20([[span(drive, 5, 60)], [span(door, 0, 20), span(door, 10, 40)]]) == "Front Door-10")
            let on = span(door, 24, 40)
            #expect(after20([[span(drive, 5, 60)], [on]], without: [on.id]) == "Driveway-5")
            #expect(after20([[span(drive, 5, 60)], [span(other, 22, 40)]]) == "Driveway-5")
        }

        @Test func veryShort() {
            #expect(walk([[span(door, 0, 1)], [span(drive, 5, 6)]]) == ["Front Door 0-1", "Driveway 5-6"])
        }

        @Test func skippedAndEnd() {
            let rows = [[span(door, 0, 20)], [span(drive, 30, 40)], [span(yard, 50, 60)]]
            #expect(next(after: door, at: 20, rows, without: [rows[1][0].id])?.camera == yard)
            #expect(next(after: yard, at: 60, rows) == nil)
            #expect(next(after: nil, at: 0, []) == nil)
        }

        @Test func startInTheMiddle() {
            #expect(walk([[span(door, 0, 20)], [span(drive, 30, 40)]], from: 12) == ["Front Door 12-20", "Driveway 30-40"])
        }

        @Test func previous() {
            let spans = FollowOrder.sorted([[span(door, 0, 20)], [span(drive, 30, 60)]])
            #expect([50, 32, 2].map { FollowOrder.previous(before: ten + $0, in: spans)?.camera } == [drive, door, nil])
        }
    }
}
