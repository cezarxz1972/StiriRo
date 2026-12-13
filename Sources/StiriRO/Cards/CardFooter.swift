import StiriCore
import SwiftUI

/// Relative time, "ACTUALIZAT" badge, coverage badge and the "…" menu.
struct CardFooter: View {
    let story: RankedStory
    var showsCoverage = true

    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                // Byline bottom-left (journalist, else the page's desk byline), then the age.
                if let author = model.author(for: story.lead) {
                    AuthorLink(name: author)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(-1)
                    Text("·")
                }
                Text(RomanianDate.smart(story.lead.publishedAt))
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            UpdatedBadge(article: story.lead)
            if showsCoverage {
                CoverageBadge(story: story)
            }
            Spacer(minLength: 4)
            StoryMenu(article: story.lead)
        }
    }
}
