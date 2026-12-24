import Foundation
import ReolinkAPI
import ReolinkBaichuan

/// One stretch of motion, inside one file.
public struct MotionSpan: Identifiable, Hashable, Sendable {
    public let camera: CameraFilterBar.CameraChannelKey, file: SearchFile, start: Date, end: Date
    /// Empty when the camera doesn't say.
    public let detections: [DetectionType]

    public var id: String {
        "\(camera.deviceID) \(camera.channel) \(file.name) \(Int(start.timeIntervalSinceReferenceDate))"
    }
}

/// When something moved, going by one camera's recordings.
enum MotionTimes {
    static let joinGap: TimeInterval = 5, longestClip: TimeInterval = 600, shortest: TimeInterval = 3
    static let beforeAlert: TimeInterval = 5, afterAlert: TimeInterval = 25

    struct Alert: Hashable, Sendable {
        let time: Date
        let detection: DetectionType?
    }

    private typealias Recording = (file: SearchFile, from: Date, to: Date)
    private typealias Stretch = (start: Date, end: Date, detections: [DetectionType])

    /// `day` has to end now when it is today: how much of it was recorded decides what counts as a clip.
    static func spans(
        files: [SearchFile],
        alarms: [BaichuanAlarmVideoFile],
        alerts: [Alert],
        camera: CameraFilterBar.CameraChannelKey,
        in day: DateInterval
    ) -> [MotionSpan] {
        var names = Set<String>()
        let recordings = files
            .compactMap { file -> Recording? in
                guard let from = file.startDate, let to = file.endDate, from < to,
                      names.insert(file.name).inserted else { return nil }
                return (file, from, to)
            }
            .sorted { $0.from < $1.from }

        // Files that follow each other. A long chain is round-the-clock recording.
        var runs: [[Recording]] = []
        var runEnd = Date.distantPast
        for recording in recordings {
            if recording.from.timeIntervalSince(runEnd) <= joinGap {
                runs[runs.count - 1].append(recording)
            } else {
                runs.append([recording])
            }
            runEnd = max(runEnd, recording.to)
        }

        // Overlapping files count once.
        var recorded: TimeInterval = 0
        var counted = day.start
        for recording in recordings {
            let to = min(recording.to, day.end)
            recorded += max(0, to.timeIntervalSince(max(recording.from, counted)))
            counted = max(counted, to)
        }
        // A camera that recorded most of the day didn't only record when something moved.
        let isMostlyRecording = recorded > day.duration / 2

        // Read once, because every file looks at every entry and reading a camera's dates is slow.
        let entries = alarms.compactMap { alarm -> Stretch? in
            // An entry longer than a clip says nothing about when.
            guard let start = alarm.startDate, let end = alarm.endDate, start <= end,
                  end.timeIntervalSince(start) <= longestClip else { return nil }
            return (start, end, alarm.detections)
        }

        return runs.flatMap { run in
            // Lengths go by the whole file, so midnight can't make a long recording pass for a clip.
            let isClips = !isMostlyRecording && run.map(\.to).max()!.timeIntervalSince(run[0].from) <= longestClip
            return run.flatMap { file, start, end -> [MotionSpan] in
                let from = max(start, day.start), to = min(end, day.end)
                guard from < to else { return [] }
                let isLong = end.timeIntervalSince(start) > longestClip
                let found = stretches(
                    of: file, from: from, to: to, isClip: isClips, isLong: isLong, entries: entries, alerts: alerts
                )
                return joined(found).map {
                    MotionSpan(camera: camera, file: file, start: $0.start, end: $0.end, detections: $0.detections)
                }
            }
        }
    }

    /// The motion inside the part of one file that falls on the day.
    private static func stretches(
        of file: SearchFile, from: Date, to: Date, isClip: Bool, isLong: Bool,
        entries: [Stretch], alerts: [Alert]
    ) -> [Stretch] {
        // More than a moment of it has to fall in the file, unless all of it does.
        func counts(_ start: Date, _ end: Date) -> Bool {
            min(end, to).timeIntervalSince(max(start, from)) >= shortest || (start >= from && end <= to)
        }
        // Cut to the file, and long enough to see.
        func cut(_ start: Date, _ end: Date, _ detections: [DetectionType]) -> Stretch {
            var start = max(start, from)
            let end = min(max(end, start + shortest), to)
            start = max(min(start, end - shortest), from)
            return (start, end, detections)
        }

        let fromAlarms = entries.filter { counts($0.start, $0.end) }.map { cut($0.start, $0.end, $0.detections) }
        if !fromAlarms.isEmpty { return fromAlarms }
        if isClip { return [(from, to, file.triggers)] }

        let fromAlerts = alerts.compactMap { alert -> Stretch? in
            let start = alert.time - beforeAlert, end = alert.time + afterAlert
            guard counts(start, end) else { return nil }
            return cut(start, end, alert.detection.map { [$0] } ?? [])
        }
        if !fromAlerts.isEmpty { return fromAlerts }
        return isLong || file.triggers.isEmpty ? [] : [(from, to, file.triggers)]
    }

    private static func joined(_ stretches: [Stretch]) -> [Stretch] {
        var result: [Stretch] = []
        for stretch in stretches.sorted(by: { $0.start < $1.start }) {
            if let last = result.last, stretch.start.timeIntervalSince(last.end) <= joinGap {
                let found = Set(last.detections + stretch.detections)
                result[result.count - 1] = (last.start, max(last.end, stretch.end), DetectionType.allCases.filter(found.contains))
            } else {
                result.append(stretch)
            }
        }
        return result
    }
}
