import StiriCore
import SwiftUI

/// Small row card used for "Ultimele ore": thumbnail left, wordmark and headline right.
struct CompactCard: View {
    let story: RankedStory
    @Environment(AppModel.self) private var model

    var body: some View {
        let lead = model.current(story.lead)
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    SourceWordmark(source: story.lead.source, size: 11)
                    SubsiteTag(article: story.lead)
                }
                Text(lead.readableTitle)
                    .displayFont(size: 15, weight: .semibold)
                    .readHeadline(model.isRead(story.lead))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 2)
                CardFooter(story: story, showsCoverage: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            StoryThumbnail(article: story.lead, badgeSize: .small, coverageImageURL: story.coverageImageURL)
                .frame(width: 120, height: 90)
                .clipShape(.rect(cornerRadius: Theme.innerRadius))
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 114, alignment: .topLeading)
        .storyCard(story.lead)
    }
}
