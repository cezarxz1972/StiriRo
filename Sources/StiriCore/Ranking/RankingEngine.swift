import Foundation

/// Facade: dedup → cluster → score.
public struct RankingEngine: Sendable {
    public let configuration: RankingConfiguration

    public init(configuration: RankingConfiguration = .default) {
        self.configuration = configuration
    }

    public func rank(
        articles: [Article],
        homepageSlugs: [NewsSource: [String]],
        now: Date = .now
    ) -> [RankedStory] {
        let clusters = StoryClusterer(configuration: configuration).cluster(articles)
        return ImportanceScorer(configuration: configuration)
            .rank(clusters: clusters, homepageSlugs: homepageSlugs, now: now)
    }
}
