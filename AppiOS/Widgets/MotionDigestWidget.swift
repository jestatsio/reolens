import WidgetKit
import SwiftUI
import AppShared

/// Yesterday's counts: all alerts, the three busiest cameras and a line of the hours.
/// It counts them itself, so it is right without the app running. AGENTS.md §16.
public struct MotionDigestWidget: Widget {

    public static let kind = "io.reolens.widget.motionDigest"

    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: Self.kind,
            provider: MotionDigestProvider()
        ) { entry in
            MotionDigestView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Daily Summary")
        .description("What your cameras saw yesterday.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

public struct MotionDigestEntry: TimelineEntry {
    public let date: Date
    public let digest: SharedContainer.DailyDigestRecord?

    public init(date: Date, digest: SharedContainer.DailyDigestRecord?) {
        self.date = date
        self.digest = digest
    }
}

public struct MotionDigestProvider: TimelineProvider {
    public typealias Entry = MotionDigestEntry

    public init() {}

    public func placeholder(in context: Context) -> MotionDigestEntry {
        MotionDigestEntry(date: .now, digest: nil)
    }

    public func getSnapshot(in context: Context, completion: @escaping @Sendable (MotionDigestEntry) -> Void) {
        completion(MotionDigestEntry(date: .now, digest: DigestScheduler.yesterday()))
    }

    public func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<MotionDigestEntry>) -> Void) {
        let now = Date.now
        let calendar = Calendar.autoupdatingCurrent
        let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
            ?? now.addingTimeInterval(24 * 60 * 60)
        // The second one is ready at midnight, however late the system asks again.
        let entries = [now, midnight].map { MotionDigestEntry(date: $0, digest: DigestScheduler.yesterday(now: $0)) }
        completion(Timeline(entries: entries, policy: .after(midnight)))
    }
}

struct MotionDigestView: View {
    let entry: MotionDigestEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "moon.stars.fill").accessibilityHidden(true)
                Text("Daily Summary")
                    .font(.caption.weight(.semibold))
                if let day = entry.digest?.day {
                    Text(day, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let digest = entry.digest {
                    Text("\(digest.totalEvents)")
                        .font(.title2.weight(.bold))
                        .accessibilityLabel(digest.totalEvents == 1 ? "1 motion event" : "\(digest.totalEvents) motion events")
                }
            }

            if let digest = entry.digest, digest.totalEvents > 0 {
                ForEach(Array(digest.perCameraCounts.prefix(3)), id: \.cameraName) { row in
                    HStack(spacing: 4) {
                        Image(systemName: "video.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(row.cameraName)
                            .font(.caption)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Text("\(row.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                Spacer(minLength: 0)
                SparklineView(buckets: digest.hourlyBuckets)
                    .frame(height: 24)
                    .accessibilityHidden(true)
            } else {
                Text("No motion events yesterday.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }
}

struct SparklineView: View {
    let buckets: [Int]

    var body: some View {
        GeometryReader { proxy in
            let maxValue = max(buckets.max() ?? 1, 1)
            let stepX = proxy.size.width / CGFloat(max(buckets.count - 1, 1))
            Path { path in
                for (index, value) in buckets.enumerated() {
                    let x = CGFloat(index) * stepX
                    let y = proxy.size.height * (1 - CGFloat(value) / CGFloat(maxValue))
                    if index == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                }
            }
            .stroke(Color.accentColor, lineWidth: 1.5)
        }
    }
}
