import StiriCore
import SwiftUI

/// Horizontal card: full-bleed photo on the left half, text on the right half.
struct SplitCard: View {
    let story: RankedStory
    @Environment(AppModel.self) private var model
    var height: Double = 300

    var body: some View {
        let lead = model.current(story.lead)
        HStack(spacing: 0) {
            StoryThumbnail(article: story.lead, coverageImageURL: story.coverageImageURL)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    SourceWordmark(source: story.lead.source)
                    SubsiteTag(article: story.lead)
                }
                Text(lead.readableTitle)
                    .displayFont(size: 17, weight: .bold)
                    .readHeadline(model.isRead(story.lead))
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                if !lead.summary.isEmpty {
                    Text(lead.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
                Spacer(minLength: 6)
                CardFooter(story: story)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(height: height)
        .storyCard(story.lead)
    }
}
