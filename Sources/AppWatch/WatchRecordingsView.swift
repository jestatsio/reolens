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
                    Label("Nothing in the last 24 hours", systemImage: "moon.zzz")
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
        .navigationTitle("Recent Events")
    }
}

private struct WatchRecordingRow: View {
    let event: WatchPayload.Event

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: event.systemImage)
                .font(.body)
                .foregroundStyle(.tint)
                .frame(width: 32, height: 32)
                .background(.tint.opacity(0.2), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(event.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(event.cameraName)
                    .lineLimit(1)
                Text(event.date, style: .time)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
