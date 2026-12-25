import ReolinkAPI
import SwiftUI

/// The day with an arrow on each side, and a calendar that marks the days with clips.
struct RecordingDayPicker: View {
    @Binding private var day: Date
    private let daysWithClips: @MainActor (Date) async -> Set<Int>
    @State private var showsCalendar = false

    /// - Parameter daysWithClips: The days of a month that have clips, as numbers.
    init(day: Binding<Date>, daysWithClips: @escaping @MainActor (Date) async -> Set<Int>) {
        self._day = day
        self.daysWithClips = daysWithClips
    }

    var body: some View {
        HStack(spacing: 4) {
            arrow("Previous day", systemImage: "chevron.backward", to: RecordingDays.step(from: day, by: -1))
                .keyboardShortcut(.leftArrow, modifiers: .command)
            Button { showsCalendar = true } label: {
                Label(RecordingDays.title(of: day), systemImage: "calendar").labelStyle(.titleAndIcon)
            }
            .accessibilityLabel("Day, \(RecordingDays.title(of: day))")
            .help("Choose a day.")
            .popover(isPresented: $showsCalendar) {
                RecordingCalendar(day: $day, daysWithClips: daysWithClips)
                    .presentationCompactAdaptation(.popover)
            }
            arrow("Next day", systemImage: "chevron.forward", to: RecordingDays.step(from: day, by: 1))
                .keyboardShortcut(.rightArrow, modifiers: .command)
        }
    }

    private func arrow(_ title: LocalizedStringKey, systemImage: String, to other: Date?) -> some View {
        Button(title, systemImage: systemImage) {
            if let other { day = other }
        }
        .labelStyle(.iconOnly)
        .disabled(other == nil)
        .help(title)
    }
}

/// The days that can be picked. Nothing after today was recorded yet.
enum RecordingDays {
    /// Nil after today.
    static func step(from day: Date, by days: Int, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        guard let other = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: day)),
              other <= now else { return nil }
        return other
    }

    /// "Today", "Yesterday", or "Thu, Dec 24". Another year is named.
    static func title(of day: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = step(from: now, by: -1, now: now, calendar: calendar), calendar.isDate(day, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .month(.abbreviated).day()
        style = calendar.isDate(day, equalTo: now, toGranularity: .year) ? style.weekday(.abbreviated) : style.year()
        return day.formatted(style)
    }
}

/// One month of the calendar.
struct RecordingMonth: Hashable {
    /// Midnight of its first day.
    let start: Date
    let days: [Date]
    /// Empty places before the first day.
    let blanks: Int

    init(of date: Date, calendar: Calendar) {
        let start = calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
        self.start = start
        days = (calendar.range(of: .day, in: .month, for: start) ?? 1..<2).compactMap {
            calendar.date(byAdding: .day, value: $0 - 1, to: start)
        }
        blanks = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
    }

    /// Nil for a month that hasn't begun.
    func turned(by months: Int, now: Date = Date(), calendar: Calendar) -> RecordingMonth? {
        guard let other = calendar.date(byAdding: .month, value: months, to: start), other <= now else { return nil }
        return RecordingMonth(of: other, calendar: calendar)
    }
}

private struct RecordingCalendar: View {
    @Binding var day: Date
    let daysWithClips: @MainActor (Date) async -> Set<Int>

    @State private var month: RecordingMonth
    @State private var marked: Set<Int> = []
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric private var cellSize: CGFloat = 34

    /// Cameras count months the Gregorian way. The week starts where the person's does.
    private static var calendar: Calendar {
        var calendar = Calendar.gregorian
        calendar.locale = .current
        calendar.firstWeekday = Calendar.current.firstWeekday
        return calendar
    }

    init(day: Binding<Date>, daysWithClips: @escaping @MainActor (Date) async -> Set<Int>) {
        self._day = day
        self.daysWithClips = daysWithClips
        self._month = State(initialValue: RecordingMonth(of: day.wrappedValue, calendar: Self.calendar))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Text(month.start, format: Date.FormatStyle(calendar: Self.calendar).month(.wide).year())
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                arrow("Previous month", systemImage: "chevron.backward", by: -1)
                arrow("Next month", systemImage: "chevron.forward", by: 1)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 30), spacing: 2), count: 7), spacing: 2) {
                ForEach(Array(weekdays.enumerated()), id: \.offset) { _, letter in
                    Text(letter)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        // Every day says its weekday.
                        .accessibilityHidden(true)
                }
                ForEach(0..<month.blanks, id: \.self) { _ in Color.clear.frame(height: 1).accessibilityHidden(true) }
                ForEach(month.days, id: \.self) { cell(for: $0) }
            }
            Divider()
            Text("A dot marks a day with recordings.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 7 * min(cellSize, 44) + 44)
        .task(id: month) {
            marked = []
            // Whoever turns several months asks only for the last one.
            try? await Task.sleep(for: .seconds(0.3))
            if Task.isCancelled { return }
            let found = await daysWithClips(month.start)
            if !Task.isCancelled { marked = found }
        }
    }

    private var weekdays: [String] {
        let letters = Self.calendar.veryShortStandaloneWeekdaySymbols
        let first = Self.calendar.firstWeekday - 1
        return Array(letters[first...] + letters[..<first])
    }

    private func arrow(_ title: LocalizedStringKey, systemImage: String, by months: Int) -> some View {
        let other = month.turned(by: months, calendar: Self.calendar)
        return Button(title, systemImage: systemImage) {
            if let other { month = other }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .disabled(other == nil)
        .help(title)
    }

    private func cell(for date: Date) -> some View {
        let isSelected = Self.calendar.isDate(date, inSameDayAs: day)
        let number = Self.calendar.component(.day, from: date)
        let hasClips = marked.contains(number)
        return Button {
            day = date
            dismiss()
        } label: {
            VStack(spacing: 2) {
                Text(number, format: .number)
                    .fontWeight(isSelected ? .bold : .regular)
                    .minimumScaleFactor(0.5)
                Circle()
                    .frame(width: 5, height: 5)
                    .opacity(hasClips ? 1 : 0)
            }
            .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .frame(maxWidth: .infinity, minHeight: min(cellSize, 44))
            .background { if isSelected { Circle().fill(.tint) } }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(date > Date())
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
        .accessibilityValue(hasClips ? "Has recordings" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
