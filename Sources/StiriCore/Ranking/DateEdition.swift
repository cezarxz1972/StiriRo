import Foundation

/// "Ediție pe dată": any past Bucharest calendar day laid out exactly like "Astăzi", through the
/// same dedup → cross-source clustering → importance scoring pipeline.
///
/// The only difference is the clock: recency is measured from the end of the chosen day (or the
/// real time, for today), never from `Date.now`, which would decay every story of a past day to
/// a zero recency score and leave the ranking to chance.
public enum DateEdition {
    /// Most articles ranked for one day (a busy day across six outlets is ~900).
    public static let articleLimit = 1200

    /// The "now" a day is ranked against: the end of that day, or `now` for today.
    public static func referenceDate(for day: CalendarDay, now: Date = .now) -> Date {
        day >= CalendarDay(containing: now) ? now : day.nextStart
    }

    /// The day's articles: strictly within the Bucharest day, one copy per canonical URL (a real
    /// headline beats a slug placeholder, a journalist beats a desk), newest first.
    public static func articles(_ articles: [Article], on day: CalendarDay) -> [Article] {
        Array(SearchMatcher.merge(local: [], remote: DateArchiveProvider.filter(articles, to: day))
            .sorted { ($0.publishedAt, $0.id) > ($1.publishedAt, $1.id) }
            .prefix(articleLimit))
    }

    /// Ranked stories for the day, as `RankingEngine` ranks "Astăzi".
    public static func rank(_ articles: [Article], on day: CalendarDay, now: Date = .now,
                            engine: RankingEngine = RankingEngine()) -> [RankedStory] {
        engine.rank(articles: Self.articles(articles, on: day), homepageSlugs: [:], now: referenceDate(for: day, now: now))
    }

    /// Masthead title: "Știri 15 Februarie 2023".
    public static func mastheadTitle(_ day: CalendarDay) -> String { "Știri \(day.title)" }

    /// Parses what the user typed in the date field ("15 februarie 2023", "15 feb 2023",
    /// "15.02.2023", "2023-02-15", "ieri"). Extra words are ignored; a future day is refused.
    public static func parseDay(_ text: String, now: Date = .now) -> CalendarDay? {
        guard let query = DateQueryParser.parse(text, now: now) else { return nil }
        return query.day <= CalendarDay(containing: now) ? query.day : nil
    }
}
