#if !os(macOS)
import ReolinkAPI
import SwiftUI

/// Motion events from the last 24 hours, as the iPhone sent them. Rows
/// can't be played; recordings are watched on the iPhone.
struct WatchRecordingsView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        // Re-evaluated each minute so events age out while the screen is open.
        TimelineView(.everyMinute) { context in
            let events = model.recentEvents(now: context.date)
            if events.isEmpty {
                ContentUnavailableView {
                    Label("Nothing in the last 24 h", systemImage: "moon.zzz")
                } description: {
                    Text("Motion events will appear here as your cameras detect activity.")
                        .multilineTextAlignment(.center)
                }
            } else {
                List(events) { event in
                    WatchRecordingRow(event: event)
                }
                .listStyle(.carousel)
            }
        }
        .navigationTitle("Last 24 h")
    }
}

private struct WatchRecordingRow: View {
    let event: WatchPayload.Event

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(event.cameraName)
                    .font(.headline)
                    .lineLimit(2)
                Spacer()
                Text(event.date, style: .time)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if !event.labels.isEmpty {
                Text(event.labels.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
