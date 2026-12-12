import StiriCore
import SwiftUI

/// Relative time, coverage badge and the "…" menu.
struct CardFooter: View {
    let story: RankedStory
    var showsCoverage = true

    var body: some View {
        HStack(spacing: 8) {
            Text(RomanianDate.relative(story.lead.publishedAt))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if showsCoverage {
                CoverageBadge(story: story)
            }
            Spacer(minLength: 4)
            StoryMenu(article: story.lead)
        }
    }
}
