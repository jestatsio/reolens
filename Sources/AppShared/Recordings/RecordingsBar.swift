import SwiftUI

extension FocusedValues {
    /// What ⌘R does while Recordings show. The Mac's menu has the same keys, and wins.
    @Entry public var refreshRecordings: (@MainActor @Sendable () -> Void)?
}

/// The day and the Filter menu in the toolbar, how many clips there are under the
/// title, and ⌘R. On iPhone, whose toolbar is too narrow, the day is a row below it.
struct RecordingsBar<More: View>: ViewModifier {
    @Binding var day: Date
    @Binding var filter: RecordingFilter
    /// To choose from. Empty in one camera's own Recordings.
    let cameras: [CameraChannelKey]
    let bookmarks: Int
    let subtitle: String
    /// Not while clips of all days show.
    let picksDay: Bool
    let daysWithClips: @MainActor (Date) async -> Set<Int>
    let refresh: @MainActor () async -> Void
    @ViewBuilder let more: () -> More

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var widthClass
    #endif

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            if dayIsBelow {
                dayPicker
                    .buttonStyle(.borderless)
                    .padding(.vertical, 6)
            }
            content
        }
        .navigationSubtitle(subtitle)
        .toolbar {
            // Default placement on purpose. A Mac sheet, which is how the grid
            // opens a camera, hides `.primaryAction` and `.secondaryAction`.
            if !dayIsBelow {
                ToolbarItem { dayPicker }
            }
            ToolbarItem {
                RecordingFilterMenu(
                    filter: $filter, cameras: cameras, bookmarks: bookmarks, refresh: startRefresh, more: more
                )
            }
        }
        .focusedSceneValue(\.refreshRecordings, startRefresh)
        // A shortcut on the menu's own item works only while the menu is open.
        .background {
            Button("Refresh", action: startRefresh)
                .keyboardShortcut("r", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private var dayIsBelow: Bool {
        #if os(iOS)
        widthClass == .compact
        #else
        false
        #endif
    }

    private var dayPicker: some View {
        RecordingDayPicker(day: $day, daysWithClips: daysWithClips).disabled(!picksDay)
    }

    private var startRefresh: @MainActor @Sendable () -> Void {
        let refresh = self.refresh
        return { Task { await refresh() } }
    }
}
