import Foundation
import ReolinkAPI
import SwiftUI

/// How much of the day the timeline shows at once.
enum FollowWindow: TimeInterval, CaseIterable, Identifiable {
    case tenMinutes = 600, hour = 3600, day = 86_400

    var id: Self { self }

    var label: String {
        switch self {
        case .tenMinutes: "10 Minutes"
        case .hour: "1 Hour"
        case .day: "Whole Day"
        }
    }

    /// With `time` in the middle, except at the ends of the day.
    /// - Parameter day: The whole day, also one with 23 or 25 hours.
    func range(around time: Date, in day: DateInterval) -> DateInterval {
        guard self != .day, rawValue < day.duration else { return day }
        let start = min(max(day.start, time - rawValue / 2), day.end - rawValue)
        return DateInterval(start: start, duration: rawValue)
    }

    /// The time at `x`, from 0 to 1. Beside a motion, that is where the motion starts.
    static func time(at x: Double, in range: DateInterval, near spans: [MotionSpan]) -> Date {
        let time = range.start + min(max(x, 0), 1) * range.duration
        func distance(_ span: MotionSpan) -> TimeInterval {
            max(0, span.start.timeIntervalSince(time), time.timeIntervalSince(span.end))
        }
        guard let nearest = spans.min(by: { distance($0) < distance($1) }), distance(nearest) > 0,
              distance(nearest) <= range.duration * 0.02 else { return time }
        return nearest.start
    }
}

/// One row for each camera, with one time across all of them.
struct FollowTimeline: View {
    let rows: [FollowRow]
    /// The whole day.
    let day: DateInterval
    let time: Date
    let window: FollowWindow
    let onScreen: CameraChannelKey?
    let stay: (CameraChannelKey, Date) -> Void
    let seek: (Date) -> Void
    /// To the next or the previous motion of any camera.
    let step: (_ isForward: Bool) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    /// While a finger moves the time. The window stands still then. Also ends when the system
    /// takes the touch away.
    @GestureState private var drag: Drag?
    /// The same for the end of the gesture, when `drag` may be gone already. One that was
    /// cut off stays here, so it goes by where it began.
    @State private var last: (start: CGPoint, drag: Drag)?

    private struct Drag {
        /// The person can also have meant to scroll the rows.
        let isSideways: Bool
        let range: DateInterval
        var time: Date
    }

    private var moving: Drag? { drag?.isSideways == true ? drag : nil }

    var body: some View {
        let range = moving?.range ?? window.range(around: time, in: day)
        let time = moving?.time ?? self.time
        VStack(spacing: 0) {
            scale(range, time)
            // Without gaps, so that the line for the time goes through.
            ForEach(rows) { row(for: $0, range: range, time: time) }
        }
    }

    // MARK: - The scale

    private func scale(_ range: DateInterval, _ time: Date) -> some View {
        HStack {
            if !typeSize.isAccessibilitySize { Text(range.start, format: .dateTime.hour().minute()) }
            Spacer()
            Text(time, format: .dateTime.hour().minute().second())
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
            Spacer()
            if !typeSize.isAccessibilitySize { Text(range.end, format: .dateTime.hour().minute()) }
        }
        .font(.caption)
        .monospacedDigit()
        // Beside the picture of an iPhone on its side there is little room.
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .foregroundStyle(.secondary)
        .padding(.leading, typeSize.isAccessibilitySize ? 0 : Self.nameWidth)
        .padding(.bottom, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timeline")
        .accessibilityValue(time.formatted(date: .omitted, time: .standard))
        .accessibilityHint("Swipe up or down to go to the next or previous motion.")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(true)
            case .decrement: step(false)
            @unknown default: break
            }
        }
    }

    // MARK: - One camera

    private static let nameWidth: CGFloat = 120
    #if os(macOS)
    private static let rowHeight: CGFloat = 34
    #else
    /// For a finger.
    private static let rowHeight: CGFloat = 44
    #endif

    private func row(for row: FollowRow, range: DateInterval, time: Date) -> some View {
        let isOnScreen = row.camera == onScreen
        // Beside the largest text there is no room for a bar.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            Button { stay(row.camera, self.time) } label: { name(of: row.camera, isOnScreen: isOnScreen) }
                .buttonStyle(.plain)
            bar(for: row, range: range, time: time)
                .frame(maxWidth: .infinity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.camera.label)
        .accessibilityValue(FollowWords.value(of: row, isOnScreen: isOnScreen))
        .accessibilityHint("Stays on this camera.")
        .accessibilityAddTraits(isOnScreen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { stay(row.camera, self.time) }
        .accessibilityAction(named: "Next motion on this camera") {
            if let span = row.spans.first(where: { $0.start > self.time }) { stay(row.camera, span.start) }
        }
        .accessibilityAction(named: "Previous motion on this camera") {
            if let span = FollowOrder.previous(before: self.time, in: row.spans) { stay(row.camera, span.start) }
        }
    }

    private func name(of camera: CameraChannelKey, isOnScreen: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "play.fill")
                .font(.caption2)
                .foregroundStyle(.tint)
                .opacity(isOnScreen ? 1 : 0)
            Text(camera.label)
                .fontWeight(isOnScreen ? .bold : .regular)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        }
        .font(.subheadline)
        .frame(width: typeSize.isAccessibilitySize ? nil : Self.nameWidth, alignment: .leading)
        .frame(minHeight: Self.rowHeight)
        .contentShape(.rect)
        .help(camera.label)
    }

    @ViewBuilder
    private func bar(for row: FollowRow, range: DateInterval, time: Date) -> some View {
        switch row.state {
        case .loading: note("Looking…")
        case .failed: note("Didn't answer")
        case .ready where row.files.isEmpty: note("No recordings")
        case .ready:
            GeometryReader { proxy in
                let width = proxy.size.width
                Canvas { context, size in draw(row, range, time, in: context, size) }
                    .contentShape(.rect)
                    .onTapGesture { place in
                        stay(row.camera, FollowWindow.time(at: place.x / max(1, width), in: range, near: row.spans))
                    }
                    // Simultaneous, so that the rows still scroll.
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 8)
                            .updating($drag) { value, drag, _ in drag = moved(drag, value, width: width, range: range) }
                            .onChanged { value in
                                let known = last?.start == value.startLocation ? last?.drag : nil
                                last = (value.startLocation, moved(known, value, width: width, range: range))
                            }
                            .onEnded { value in
                                let known = last?.start == value.startLocation ? last?.drag : nil
                                last = nil
                                let end = moved(known, value, width: width, range: range)
                                if end.isSideways { seek(end.time) }
                            }
                    )
            }
            .frame(height: Self.rowHeight)
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
    }

    private func moved(_ drag: Drag?, _ value: DragGesture.Value, width: CGFloat, range: DateInterval) -> Drag {
        var drag = drag ?? Drag(
            isSideways: abs(value.translation.width) > abs(value.translation.height), range: range, time: time
        )
        drag.time = FollowWindow.time(at: value.location.x / max(1, width), in: drag.range, near: rows.flatMap(\.spans))
        return drag
    }

    /// Only what is inside `range`. Motion is a tall bar and other recording a thin line, so
    /// that nobody has to tell them apart by color.
    private func draw(_ row: FollowRow, _ range: DateInterval, _ time: Date, in context: GraphicsContext, _ size: CGSize) {
        func x(_ date: Date) -> CGFloat { date.timeIntervalSince(range.start) / range.duration * size.width }
        func bar(_ start: Date, _ end: Date, height: CGFloat) -> Path? {
            guard end > range.start, start < range.end else { return nil }
            let left = max(0, x(start)), right = min(size.width, x(end))
            let rect = CGRect(x: left, y: (size.height - height) / 2, width: max(2, right - left), height: height)
            return Path(roundedRect: rect, cornerRadius: min(3, height / 2))
        }
        for part in row.recorded {
            if let path = bar(part.start, part.end, height: 3) { context.fill(path, with: .style(.secondary)) }
        }
        for span in row.spans {
            if let path = bar(span.start, span.end, height: 20) { context.fill(path, with: .style(.tint)) }
        }
        context.fill(Path(CGRect(x: min(max(0, x(time) - 1), size.width - 2), y: 0, width: 2, height: size.height)), with: .style(.primary))
    }
}
