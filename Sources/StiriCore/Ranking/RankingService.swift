import Foundation

/// Runs dedup/clustering/scoring off the main actor.
public actor RankingService {
    private let engine: RankingEngine

    public init(engine: RankingEngine = RankingEngine()) {
        self.engine = engine
    }

    public func rank(articles: [Article], homepageSlugs: [NewsSource: [String]], now: Date = .now) -> [RankedStory] {
        engine.rank(articles: articles, homepageSlugs: homepageSlugs, now: now)
    }
}
