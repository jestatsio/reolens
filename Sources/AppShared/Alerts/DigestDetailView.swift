import SwiftUI
import ReolinkAPI

/// The daily summary: what the cameras saw yesterday. `reolensAppSheets()` shows it after a
/// tap on its notification, and Settings has a button for it.
public struct DigestDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var digest: SharedContainer.DailyDigestRecord?
    /// What the descriptions of its day say, one line per camera.
    @State private var seen: [String] = []

    public init() {}

    public var body: some View {
        NavigationStack {
            Form {
                if let digest { content(digest) }
            }
            .formStyle(.grouped)
            .navigationTitle("Daily Summary")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 480, minHeight: 420, idealHeight: 580)
        #endif
        .task {
            digest = DigestScheduler.yesterday()
            guard let day = digest?.day else { return }
            let changes = NotificationCenter.default.notifications(named: EventDescriptions.didChange)
            seen = await Self.seen(on: day)
            for await _ in changes { seen = await Self.seen(on: day) }
        }
    }

    private static func seen(on day: Date) async -> [String] {
        EventSummarizer.lines(await EventDescriptions.shared.all().onDay(day, calendar: .autoupdatingCurrent))
    }

    @ViewBuilder
    private func content(_ digest: SharedContainer.DailyDigestRecord) -> some View {
        if !seen.isEmpty {
            Section("What was seen") {
                ForEach(seen, id: \.self) { Text($0) }
            }
        }
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(digest.totalEvents)")
                    .font(.largeTitle.weight(.semibold))
                    .monospacedDigit()
                Text(digest.totalEvents == 1 ? "motion event" : "motion events")
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            if digest.totalEvents > 0 {
                LabeledContent("Peak activity", value: DigestBuilder.name(ofHour: digest.peakHour))
            }
        } header: {
            Text(digest.day, format: .dateTime.weekday(.wide).month().day())
        }
        if digest.totalEvents > 0 {
            Section("By hour") {
                hourlyChart(buckets: digest.hourlyBuckets, peakHour: digest.peakHour)
            }
        }
        if !digest.perCameraCounts.isEmpty {
            Section("Per camera") {
                ForEach(digest.perCameraCounts, id: \.cameraName) { row in
                    LabeledContent {
                        Text("\(row.count)").monospacedDigit()
                    } label: {
                        Label(row.cameraName, systemImage: "video")
                    }
                }
            }
        }
        if !digest.perTagCounts.isEmpty {
            Section("By detection") {
                ForEach(digest.perTagCounts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }, id: \.key) { entry in
                    LabeledContent(DetectionType.fromReolinkString(entry.key)?.label ?? entry.key.capitalized) {
                        Text("\(entry.value)").monospacedDigit()
                    }
                }
            }
        }
    }

    private func hourlyChart(buckets: [Int], peakHour: Int) -> some View {
        let maxCount = max(buckets.max() ?? 1, 1)
        return VStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(buckets.indices, id: \.self) { hour in
                    Rectangle()
                        .fill(hour == peakHour ? Color.accentColor : Color.accentColor.opacity(0.45))
                        .frame(height: max(2, CGFloat(buckets[hour]) / CGFloat(maxCount) * 60))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 60, alignment: .bottom)
            HStack(spacing: 0) {
                ForEach([0, 6, 12, 18], id: \.self) { hour in
                    Text(DigestBuilder.name(ofHour: hour, short: true))
                        // Large text would break the hour in two.
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Motion events by hour")
        .accessibilityValue(buckets.indices.filter { buckets[$0] > 0 }
            .map { "\(DigestBuilder.name(ofHour: $0)), \(buckets[$0])" }.joined(separator: "; "))
    }
}
