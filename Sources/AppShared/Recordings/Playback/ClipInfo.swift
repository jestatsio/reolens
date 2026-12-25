import Foundation
import ReolinkAPI
import SwiftUI

/// What Info says about a clip.
enum ClipInfo {
    /// What isn't known is left out.
    /// - Parameters:
    ///   - size: In bytes, if the list of clips didn't say.
    ///   - resolution: That of the video, if the list of clips didn't say.
    static func rows(
        for recording: PlayableRecording, quality: RecordingQuality, storedOn: String, isOnDevice: Bool,
        size: Int64? = nil, resolution: CGSize? = nil, locale: Locale = .current
    ) -> [(name: String, value: String)] {
        let variant = recording.variant(for: quality)
        let bytes = [variant?.expectedSize, size].compactMap(\.self).first { $0 > 0 }
        let rows: [(name: String, value: String?)] = [
            ("Camera", recording.cameraName),
            ("Seen", recording.detections.kindsLabel),
            ("Length", length(of: recording, locale: locale)),
            ("Quality", pixels(of: variant?.file, or: resolution, locale: locale).map { "\(quality.label), \($0)" }),
            ("Size", bytes.map { ByteCountFormatStyle(style: .file, locale: locale).format($0) }),
            ("Stored on", storedOn),
            ("On this device", isOnDevice ? "Yes" : nil),
        ]
        return rows.compactMap { row in
            guard let value = row.value, !value.isEmpty else { return nil }
            return (name: row.name, value: value)
        }
    }

    /// "Today, 3:26 PM", under the camera's name. Empty when the camera sent no time that can be read.
    static func when(
        _ start: Date?, now: Date = Date(), locale: Locale = .current, timeZone: TimeZone = .current
    ) -> String {
        guard let start else { return "" }
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        let time = start.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: timeZone))
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)
        let day = if calendar.isDate(start, inSameDayAs: now) {
            "Today"
        } else if let yesterday, calendar.isDate(start, inSameDayAs: yesterday) {
            "Yesterday"
        } else {
            start.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: timeZone))
        }
        return "\(day), \(time)"
    }

    /// Of a clip's video, for its shape on screen.
    static func resolution(of file: SearchFile?) -> CGSize? {
        guard let width = file?.width, let height = file?.height, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    private static func length(of recording: PlayableRecording, locale: Locale) -> String? {
        guard let start = recording.startDate, let end = recording.endDate else { return nil }
        let seconds = Int(end.timeIntervalSince(start).rounded())
        guard seconds > 0 else { return nil }
        return Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide).locale(locale))
    }

    /// "3840 × 2160"
    private static func pixels(of file: SearchFile?, or known: CGSize?, locale: Locale) -> String? {
        guard let size = resolution(of: file) ?? known, size.width >= 1, size.height >= 1 else { return nil }
        let number = IntegerFormatStyle<Int>(locale: locale).grouping(.never)
        return "\(Int(size.width).formatted(number)) × \(Int(size.height).formatted(number))"
    }
}

/// The panel beside the clip, or the sheet over it on iPhone.
struct ClipInfoPanel: View {
    let rows: [(name: String, value: String)]
    let progress: @MainActor () -> ClipProgress

    var body: some View {
        Form {
            Section {
                ForEach(rows.indices, id: \.self) { index in
                    LabeledContent(rows[index].name, value: rows[index].value)
                        .textSelection(.enabled)
                }
            } header: {
                Text("Info").accessibilityAddTraits(.isHeader)
            }
            // While the clip still loads.
            if let line = progress().line {
                Section {
                    Text(line)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Streaming progress: \(line)")
                }
            }
        }
        .formStyle(.grouped)
    }
}
