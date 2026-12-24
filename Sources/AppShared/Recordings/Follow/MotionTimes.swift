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

        return runs.flatMap { run in
            // Lengths go by the whole file, so midnight can't make a long recording pass for a clip.
            let isClips = run.map(\.to).max()!.timeIntervalSince(run[0].from) <= longestClip
            return run.flatMap { file, start, end -> [MotionSpan] in
                let from = max(start, day.start), to = min(end, day.end)
                guard from < to else { return [] }
                let isLong = end.timeIntervalSince(start) > longestClip
                let stretches = stretches(
                    of: file, from: from, to: to, isClip: isClips, isLong: isLong, alarms: alarms, alerts: alerts
                )
                return joined(stretches).map {
                    MotionSpan(camera: camera, file: file, start: $0.start, end: $0.end, detections: $0.detections)
                }
            }
        }
    }

    /// The motion inside the part of one file that falls on the day.
    private static func stretches(
        of file: SearchFile, from: Date, to: Date, isClip: Bool, isLong: Bool,
        alarms: [BaichuanAlarmVideoFile], alerts: [Alert]
    ) -> [Stretch] {
        func overlaps(_ start: Date, _ end: Date) -> Bool { start < to && end > from }
        // Cut to the file, and long enough to see.
        func cut(_ start: Date, _ end: Date, _ detections: [DetectionType]) -> Stretch {
            var start = max(start, from)
            let end = min(max(min(end, to), start + shortest), to)
            start = max(min(start, end - shortest), from)
            return (start, end, detections)
        }

        let fromAlarms = alarms.compactMap { alarm -> Stretch? in
            guard let start = alarm.startDate, let end = alarm.endDate, start <= end else { return nil }
            // The other stream's files have other names, so those entries are found by time.
            guard alarm.fileName == file.name ? start <= to && end >= from : overlaps(start, end) else { return nil }
            // An entry as long as a long recording says nothing about when.
            if isLong, to.timeIntervalSince(from) - min(end, to).timeIntervalSince(max(start, from)) <= 2 { return nil }
            return cut(start, end, alarm.detections)
        }
        if !fromAlarms.isEmpty { return fromAlarms }
        if isClip { return [(from, to, file.triggers)] }

        let fromAlerts = alerts.compactMap { alert -> Stretch? in
            let start = alert.time - beforeAlert, end = alert.time + afterAlert
            guard overlaps(start, end) else { return nil }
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
