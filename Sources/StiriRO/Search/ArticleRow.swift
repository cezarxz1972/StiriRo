import StiriCore
import SwiftUI

/// Compact list row shared by Search results and the Latest wire: provider logo, headline,
/// author, exact date, downsampled thumbnail, the "▶ Video" and "ACTUALIZAT" badges.
struct ArticleRow<DateLabel: View>: View {
    let listed: Article
    var isNew = false
    /// false while the publication date is unknown and not being verified (no label at all).
    var showsDate = true
    /// Two lines of what the story says (Search).
    var showsSummary = false
    /// Search only: how far the page of a card without a real headline is.
    var reading: SearchCardHydrationQueue.State?
    @ViewBuilder var dateLabel: () -> DateLabel

    @Environment(AppModel.self) private var model

    init(article: Article, isNew: Bool = false, showsDate: Bool = true, showsSummary: Bool = false, reading: SearchCardHydrationQueue.State? = nil,
         @ViewBuilder dateLabel: @escaping () -> DateLabel) {
        listed = article
        self.isNew = isNew
        self.showsDate = showsDate
        self.showsSummary = showsSummary
        self.reading = reading
        self.dateLabel = dateLabel
    }

    var body: some View {
        let article = model.current(listed)
        // Only a headline still to come is worth hiding the one made from the address.
        let isLoading = article.isPlaceholderTitle && reading?.isUnderWay == true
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
                Text(article.readableTitle)
                    .displayFont(size: 16, weight: .semibold)
                    .readHeadline(model.isRead(article))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    // Kept in place, so the row has about the height it will have.
                    .opacity(isLoading ? 0 : 1)
                    .overlay { if isLoading { HeadlineSkeleton() } }
                // Its two lines are kept free while the page is read, so nothing below moves.
                if showsSummary, !article.summary.isEmpty || reading?.isUnderWay == true || reading == .resting {
                    Text(article.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2, reservesSpace: true)
                }
                HStack(spacing: 6) {
                    if let author = model.author(for: article) {
                        AuthorLink(name: author)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                        if showsDate { Text("·") }
                    }
                    if showsDate { dateLabel() }
                    // The site gives only so many pages a minute: said, rather than a card that seems unsigned.
                    if reading == .resting, article.isPlaceholderTitle {
                        if showsDate { Text("·") }
                        Text("titlul și autorul vin în curând")
                            .lineLimit(1)
                            .help("Site-ul dă doar câteva pagini pe minut. Pagina acestei știri este citită imediat ce îi vine rândul.")
                    }
                    if case .failed = reading, article.isPlaceholderTitle { UnreadCardActions(article: article) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            StoryThumbnail(article: article, badgeSize: .small, isAwaited: article.isPlaceholderTitle && reading != nil, isLoading: isLoading)
                .frame(width: 112, height: 74)
                .clipShape(.rect(cornerRadius: Theme.controlRadius))
        }
        // One short cross-fade when the page arrives; nothing moves or pulses while it is awaited.
        .animation(Motion.reduced, value: isLoading)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .storyCard(article)
        // Priority 1 enrichment for Latest and search rows too.
        .onAppear { model.cardAppeared(article) }
    }
}

/// Two quiet bars where the headline will be. They stand still: a list full of them costs nothing.
private struct HeadlineSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            bar.frame(maxWidth: 440)
            bar.frame(maxWidth: 260)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, 4)
        .accessibilityHidden(true)
    }

    private var bar: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(.quaternary.opacity(0.7))
            .frame(height: 11)
    }
}

/// Under a card whose page could not be read, not even from a saved copy.
private struct UnreadCardActions: View {
    let article: Article
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            Button("Reîncearcă") { model.search.retryCard(article) }
                .help("Citește din nou pagina știrii: titlul, autorul, rezumatul și poza")
            Button("Deschide") { model.open(article) }
                .help("Deschide știrea")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.leading, 4)
    }
}
