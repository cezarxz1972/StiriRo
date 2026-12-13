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

extension RankingService {
    /// "Ediție pe dată": one Bucharest day ranked like Astăzi, against the end of that day.
    public func rank(day: CalendarDay, articles: [Article], now: Date = .now) -> [RankedStory] {
        DateEdition.rank(articles, on: day, now: now, engine: engine)
    }
}
