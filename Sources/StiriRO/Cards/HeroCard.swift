import StiriCore
import SwiftUI

/// Vertical card: 16:10 photo on top, wordmark, bold headline, footer.
struct HeroCard: View {
    let story: RankedStory
    @Environment(AppModel.self) private var model
    var headlineSize: Double = 19
    var showsSummary = false

    var body: some View {
        let lead = model.current(story.lead)
        VStack(alignment: .leading, spacing: 0) {
            StoryThumbnail(article: story.lead, coverageImageURL: story.coverageImageURL)
                .aspectRatio(16 / 10, contentMode: .fit)
                // Sized before the text: otherwise it is offered half the card and leaves a gap.
                .layoutPriority(1)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    SourceWordmark(source: story.lead.source)
                    SubsiteTag(article: story.lead)
                }
                Text(lead.readableTitle)
                    .displayFont(size: headlineSize, weight: .bold)
                    .readHeadline(model.isRead(story.lead))
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if showsSummary, !lead.summary.isEmpty {
                    Text(lead.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                Spacer(minLength: 6)
                CardFooter(story: story)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 12)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .storyCard(story.lead)
    }
}
