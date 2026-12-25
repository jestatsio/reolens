import SwiftUI

/// Today in a few words, above the first section of All Recordings.
struct TodayDigestRow: View {
    let digest: EventSummarizer.DailyDigest

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(digest.headline).font(.subheadline.weight(.semibold))
            ForEach(digest.bulletPoints, id: \.self) { line in
                Text("• \(line)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Above the clips of the cameras that did answer.
struct MissingClipsRow: View {
    let text: String
    let isLoading: Bool
    let tryAgain: () -> Void

    var body: some View {
        // One line where it fits, also with large text.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { content }
            VStack(alignment: .leading, spacing: 8) { content }
        }
        .font(.subheadline)
    }

    @ViewBuilder
    private var content: some View {
        Label(text, systemImage: "exclamationmark.triangle")
        Button("Try Again", action: tryAgain).disabled(isLoading)
    }
}
