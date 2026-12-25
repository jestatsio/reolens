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
