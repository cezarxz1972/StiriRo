import StiriCore
import SwiftUI

/// Compact list row shared by Search results and the Latest wire: provider logo, headline,
/// author, exact date, downsampled thumbnail, the "▶ Video" and "ACTUALIZAT" badges.
struct ArticleRow<DateLabel: View>: View {
    let article: Article
    var isNew = false
    /// false while the publication date is unknown and not being verified (no label at all).
    var showsDate = true
    @ViewBuilder var dateLabel: () -> DateLabel

    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    SourceWordmark(source: article.source, size: 11)
                    SubsiteTag(article: article)
                    if isNew {
                        Text("NOU")
                            .font(.system(size: 10, weight: .heavy))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.accent, in: .capsule)
                            .accessibilityLabel("Știre nouă")
                    }
                    UpdatedBadge(article: article, includesOutletEdits: true)
                }
                Text(article.title)
                    .displayFont(size: 16, weight: .semibold)
                    .readHeadline(model.isRead(article))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    if let author = model.author(for: article) {
                        AuthorLink(name: author)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                        if showsDate { Text("·") }
                    }
                    if showsDate { dateLabel() }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            StoryThumbnail(article: article, badgeSize: .small)
                .frame(width: 112, height: 74)
                .clipShape(.rect(cornerRadius: Theme.controlRadius))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .storyCard(article)
        // Priority 1 enrichment for Latest and search rows too.
        .onAppear { model.cardAppeared(article) }
    }
}
