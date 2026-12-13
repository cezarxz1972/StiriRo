import StiriCore
import SwiftUI

/// Byline, relative time, "ACTUALIZAT" badge, coverage badge and the "…" menu.
///
/// Layout priority: the time never truncates, the journalist's name comes next, and the
/// badges give way first (coverage shrinks to "N surse", then to its logos; "ACTUALIZAT" to an
/// icon), so a name is only shortened when the card is genuinely too narrow.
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
                        .frame(minWidth: min(Double(author.count) * 6.5, 96), alignment: .leading)
                    Text("·")
                }
                Text(RomanianDate.smart(story.lead.publishedAt))
                    .lineLimit(1)
                    .fixedSize()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .layoutPriority(2)
            UpdatedBadge(article: story.lead, compactable: true)
                .layoutPriority(1)
            if showsCoverage {
                CoverageBadge(story: story)
            }
            Spacer(minLength: 4)
            StoryMenu(article: story.lead)
                .layoutPriority(3)
        }
        // Priority 1 enrichment: a card without a journalist's name asks for it when shown.
        .onAppear { model.cardAppeared(story.lead) }
    }
}
