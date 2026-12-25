import SwiftUI
import ReolinkAPI

/// The rows above the list in `RecordingsView`, under its date picker:
///
///   1. `MonthRecordingDensity` calendar density strip.
///   2. `DayTimelineStrip` (when there are visible files).
///   3. `AIEventFilterBar`.
public struct RecordingsScreenHeader: View {
    @Bindable public var loader: RecordingsLoader
    @Binding public var aiFilter: Set<DetectionType>
    public let filteredFiles: [SearchFile]
    public let onTapTimelineSegment: (SearchFile) -> Void

    public init(
        loader: RecordingsLoader,
        aiFilter: Binding<Set<DetectionType>>,
        filteredFiles: [SearchFile],
        onTapTimelineSegment: @escaping (SearchFile) -> Void
    ) {
        self.loader = loader
        self._aiFilter = aiFilter
        self.filteredFiles = filteredFiles
        self.onTapTimelineSegment = onTapTimelineSegment
    }

    public var body: some View {
        VStack(spacing: 0) {
            MonthRecordingDensity(
                selectedDate: $loader.selectedDate,
                monthStatuses: loader.monthStatuses
            )
            .reolensGlassToolbar()
            if !filteredFiles.isEmpty {
                DayTimelineStrip(
                    day: loader.selectedDate,
                    files: filteredFiles,
                    events: loader.dayEvents(),
                    onTapSegment: onTapTimelineSegment
                )
                .reolensGlassToolbar()
            }
            // 0.6.0 — hide the AI filter when there are no files at
            // all. The chip row is useless when there's nothing to
            // filter, and it was contributing ~46pt of "blank-feeling
            // header" above the empty-state message. Keep it visible
            // when files exist but the *filtered* subset is empty
            // so the user can clear the active filter back down.
            if !loader.files.isEmpty {
                AIEventFilterBar(selected: $aiFilter)
                    .reolensGlassToolbar()
            }
        }
    }
}
