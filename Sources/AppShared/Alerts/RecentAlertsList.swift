#if os(macOS)
import SwiftUI
import ReolinkAPI

/// The latest alerts in the Mac's menu bar, from the same list as Activity, so they are
/// still there after a restart. A click opens what a click in Activity does.
///
/// Only on the Mac: iPhone and iPad have no menu bar for apps.
public struct RecentAlertsList: View {
    private let store: CameraStore
    private let showApp: () -> Void

    @State private var records: [NotificationRecord] = []
    @State private var isLoading = true
    @State private var hovered: NotificationRecord.ID?

    /// - Parameter showApp: Brings the main window to the front.
    public init(store: CameraStore, showApp: @escaping () -> Void) {
        self.store = store
        self.showApp = showApp
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if records.isEmpty, !isLoading {
                    Text("No alerts yet")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(14)
                }
                ForEach(records) { record in
                    row(for: record)
                    Divider()
                }
            }
        }
        .task {
            let history = store.places.alerts
            let changes = NotificationCenter.default.notifications(named: NotificationHistory.didChange, object: history)
            await load(history)
            for await _ in changes { await load(history) }
        }
    }

    private func load(_ history: NotificationHistory) async {
        records = ActivityFeed.recent(await history.load() ?? [])
        isLoading = false
    }

    @ViewBuilder
    private func row(for record: NotificationRecord) -> some View {
        if let target = ActivityFeed.target(for: record, cameras: store.cameras) {
            Button { open(record) } label: {
                label(for: record)
                    .background(.quaternary.opacity(hovered == record.id ? 1 : 0))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 ? record.id : hovered == record.id ? nil : hovered }
            .accessibilityHint(target.clipAt == nil ? "Opens live video." : "Opens the recording.")
        } else {
            // Its camera was removed. It stays readable.
            label(for: record).accessibilityElement(children: .combine)
        }
    }

    private func label(for record: NotificationRecord) -> some View {
        HStack(spacing: 10) {
            Image(systemName: record.kind?.systemImage ?? "circle.fill")
                .foregroundStyle(.tint)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.cameraName).font(.callout.weight(.medium))
                Text("\(record.kind?.label ?? record.title) · \(Self.time(of: record.timestamp))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func open(_ record: NotificationRecord) {
        // Anew, because the alert may be a minute old by now.
        guard let target = ActivityFeed.target(for: record, cameras: store.cameras) else { return }
        AppIntentFocus.request(target.focus)
        showApp()
    }

    /// With the day, unless it is today.
    static func time(of date: Date, calendar: Calendar = .current) -> String {
        calendar.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}
#endif
