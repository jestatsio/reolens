import Foundation
import ReolinkAPI

/// What Follow the Action says.
enum FollowWords {
    static let title = "Follow the Action"
    static let icon = "point.topleft.down.to.point.bottomright.curvepath"

    /// Why there is nothing to follow. Each is another thing, and says so on screen.
    enum Empty: Equatable {
        case looking(answered: Int, of: Int)
        /// No camera could be asked.
        case noAnswer
        /// There are recordings, but nobody knows when something moved.
        case noTimes
        case noMotion
    }

    /// Nil as soon as there is any motion.
    static func empty(_ rows: [FollowRow]) -> Empty? {
        guard rows.allSatisfy(\.spans.isEmpty) else { return nil }
        let answered = rows.count(where: { $0.state != .loading })
        if answered < rows.count { return .looking(answered: answered, of: rows.count) }
        if rows.allSatisfy({ $0.state == .failed }) { return .noAnswer }
        return rows.contains { !$0.files.isEmpty } ? .noTimes : .noMotion
    }

    /// What was seen. Nil in a quiet part.
    static func kinds(_ stop: FollowStop) -> String? {
        stop.span.map { $0.detections.kindsLabel ?? DetectionType.motion.label }
    }

    /// "Driveway, Person, 3:12 PM"
    static func spoken(_ stop: FollowStop) -> String {
        [stop.camera.label, kinds(stop), stop.from.formatted(date: .omitted, time: .shortened)]
            .compactMap(\.self).joined(separator: ", ")
    }

    /// The rest of a row for VoiceOver, after the camera's name.
    static func value(of row: FollowRow, isOnScreen: Bool) -> String {
        let recorded = switch row.state {
        case .loading: "Looking for motion"
        case .failed: "Didn't answer"
        case .ready where row.files.isEmpty: "No recordings"
        case .ready: row.spans.count == 1 ? "1 motion" : "\(row.spans.count) motions"
        }
        return isOnScreen ? "On screen, \(recorded)" : recorded
    }
}
