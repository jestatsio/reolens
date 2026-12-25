import SwiftUI

/// How much of a clip has arrived.
struct ClipProgress {
    var received: Int64 = 0
    /// 0 when the camera didn't say.
    var total: Int64 = 0
    var startedAt: Date?
    var isComplete = false

    /// "3.2 MB / 42 MB · 1.1 MB/s". Nil before the first bytes, and once all are there.
    var line: String? {
        guard !isComplete, received > 0 else { return nil }
        let amount = total > received ? "\(Self.text(received)) / \(Self.text(total))" : Self.text(received)
        return [amount, speed].compactMap(\.self).joined(separator: " · ")
    }

    var speed: String? {
        guard let startedAt, received > 0 else { return nil }
        let elapsed = Date().timeIntervalSince(startedAt)
        guard elapsed > 0.25 else { return nil }
        return "\(Self.text(Int64(Double(received) / elapsed)))/s"
    }

    static func text(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }
}

/// Shown before the first picture of a clip. An indeterminate spinner when the camera
/// didn't say how large the clip is.
struct RecordingDownloadProgressPanel: View {
    let progress: ClipProgress
    let title: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "arrow.down.circle")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                .accessibilityHidden(true)
            Text(title).font(.headline)
            content
        }
        .frame(maxWidth: .infinity)
        .padding(20)
    }

    @ViewBuilder
    private var content: some View {
        let received = progress.received
        let total = max(progress.total, received)
        if total > 0 {
            ProgressView(value: min(1.0, Double(received) / Double(total)))
                .frame(maxWidth: 320)
                .accessibilityLabel(title)
            HStack(spacing: 6) {
                Text("\(ClipProgress.text(received)) / \(ClipProgress.text(total))")
                if let speed = progress.speed {
                    Text("·").foregroundStyle(.tertiary)
                    Text(speed)
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        } else {
            ProgressView().controlSize(.regular)
            Text("Starting…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
