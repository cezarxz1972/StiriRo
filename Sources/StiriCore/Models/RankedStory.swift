import Foundation

/// A story (one or more articles covering the same event) with its importance score.
public struct RankedStory: Identifiable, Hashable, Sendable {
    /// The article shown on the card (best image, most prominent source).
    public let lead: Article
    /// Coverage of the same story by other outlets (excluding `lead`).
    public let related: [Article]
    public let breakdown: ScoreBreakdown
    /// Position on any homepage (0 = hero), if the story is featured.
    public let homepageRank: Int?

    public init(lead: Article, related: [Article], breakdown: ScoreBreakdown, homepageRank: Int?) {
        self.lead = lead
        self.related = related
        self.breakdown = breakdown
        self.homepageRank = homepageRank
    }

    public var id: String { lead.id }
    public var score: Double { breakdown.total }
    public var allArticles: [Article] { [lead] + related }
    public var sources: [NewsSource] {
        var seen: [NewsSource] = []
        for article in allArticles where !seen.contains(article.source) {
            seen.append(article.source)
        }
        return seen
    }
    public var sourceCount: Int { sources.count }
    public var isNoise: Bool { lead.isNoise }
    /// The first real picture another outlet has for the story. The card shows its lead article's own
    /// picture; this one is only for a lead whose feed and page both have none.
    public var coverageImageURL: URL? { related.lazy.compactMap(\.imageURL).first { !PromoImageFilter.isPromo($0) } }
    public var newestDate: Date { allArticles.map(\.publishedAt).max() ?? lead.publishedAt }
}

extension RankedStory {
    /// A standalone story for a single article (saved items, history).
    public init(article: Article) {
        self.init(lead: article, related: [], breakdown: ScoreBreakdown(), homepageRank: nil)
    }

    /// The same story with `source`'s article as the lead (used on per-outlet pages).
    public func focused(on source: NewsSource) -> RankedStory {
        guard lead.source != source, let match = related.first(where: { $0.source == source }) else { return self }
        let others = allArticles.filter { $0.id != match.id }
        return RankedStory(lead: match, related: others, breakdown: breakdown, homepageRank: homepageRank)
    }

    /// The same story led by an article from the chosen parts of the Știrile ProTV site; nil when
    /// none of them wrote about it. Other outlets stay as its coverage.
    public func focused(onSubsites ids: Set<String>) -> RankedStory? {
        guard !ids.isEmpty else { return self }
        let isChosen = { (article: Article) in article.source == .protv && ProTVEcosystemRegistry.contains(article.url, in: ids) }
        if isChosen(lead) { return self }
        guard let match = related.first(where: isChosen) else { return nil }
        return RankedStory(lead: match, related: allArticles.filter { $0.id != match.id }, breakdown: breakdown, homepageRank: homepageRank)
    }
}
