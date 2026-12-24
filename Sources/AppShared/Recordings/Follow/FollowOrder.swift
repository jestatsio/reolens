import Foundation

/// What the one large video shows next. Nothing else decides that.
enum FollowOrder {
    static let worthJoining: TimeInterval = 2

    /// By start, then by row.
    static func sorted(_ rows: [[MotionSpan]]) -> [MotionSpan] {
        rows.enumerated()
            .flatMap { row, spans in spans.map { (row: row, span: $0) } }
            .sorted { ($0.span.start, $0.row) < ($1.span.start, $1.row) }
            .map(\.span)
    }

    /// `spans` must be `sorted`. The caller starts at `max(time, span.start)`.
    static func next(
        after camera: CameraFilterBar.CameraChannelKey?,
        at time: Date,
        in spans: [MotionSpan],
        without skipped: Set<MotionSpan.ID> = []
    ) -> MotionSpan? {
        let ahead = spans.filter {
            !skipped.contains($0.id) && ($0.start >= time || $0.end.timeIntervalSince(time) >= worthJoining)
        }
        // The same motion going on in the camera's next file.
        if let camera, let same = ahead.first(where: { $0.camera == camera && $0.start <= time + MotionTimes.joinGap }) {
            return same
        }
        return ahead.first
    }

    /// The last that starts over 3 s before, so pressing it again goes one further.
    static func previous(before time: Date, in spans: [MotionSpan]) -> MotionSpan? {
        spans.last { time.timeIntervalSince($0.start) > 3 }
    }
}
