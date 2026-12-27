import Foundation

/// The last few past days read for the briefing, in memory only: switching window or outlets on
/// a day already loaded needs no network. Least recently used days leave first.
public struct BriefingDayCache: Sendable {
    /// One past day: what was found, and how each outlet's archive answered.
    public struct Day: Sendable {
        public var articles: [Article] = []
        /// `articles` ranked and clustered (`DateEdition.rank`).
        public var stories: [RankedStory] = []
        /// Articles changed after `stories` was ranked.
        public var needsRanking = false
        /// The local database was read for this day.
        public var hasLocalArticles = false
        /// Final answers only. An outlet without one was never asked, or its request was cancelled.
        public var statuses: [NewsSource: SourceArchiveStatus] = [:]

        public init() {}

        /// Merges a batch; a real headline, exact time or byline replaces a poorer copy.
        public mutating func add(_ batch: [Article]) {
            let known = Set(articles)
            // Outlets repeat what they already sent with every batch.
            let changed = batch.filter { !known.contains($0) }
            guard !changed.isEmpty else { return }
            articles = SearchMatcher.merge(local: articles, remote: changed)
            needsRanking = true
        }

        /// Lets go of stories that turned out to be of another day.
        public mutating func remove(_ ids: Set<String>) {
            guard !ids.isEmpty else { return }
            let before = articles.count
            articles.removeAll { ids.contains($0.id) }
            if articles.count != before { needsRanking = true }
        }

        /// Replaces articles whose page was read, in the list and inside their stories, without
        /// ranking again (lines do not jump around).
        public mutating func patch(_ updated: [String: Article]) {
            guard !updated.isEmpty else { return }
            let replace = { (copy: Article) in updated[copy.id]?.merged(with: copy) ?? copy }
            articles = articles.map(replace)
            stories = stories.map { story in
                guard story.allArticles.contains(where: { updated[$0.id] != nil }) else { return story }
                return RankedStory(lead: replace(story.lead), related: story.related.map(replace),
                                   breakdown: story.breakdown, homepageRank: story.homepageRank)
            }
        }
    }

    public let capacity: Int
    private var days: [CalendarDay: Day] = [:]
    /// Oldest use first.
    private var order: [CalendarDay] = []

    public init(capacity: Int = 5) { self.capacity = max(1, capacity) }

    public var cachedDays: [CalendarDay] { order }

    public func day(_ day: CalendarDay) -> Day? { days[day] }

    /// Changes (or creates) a day and marks it as the most recently used.
    public mutating func update(_ day: CalendarDay, _ change: (inout Day) -> Void) {
        change(&days[day, default: Day()])
        order.removeAll { $0 == day }
        order.append(day)
        while order.count > capacity { days[order.removeFirst()] = nil }
    }

    /// The outlets among `sources` whose archive has not answered yet for `day`.
    public func missingSources(on day: CalendarDay, from sources: [NewsSource]) -> [NewsSource] {
        let answered = days[day]?.statuses ?? [:]
        return sources.filter { answered[$0] == nil }
    }

    /// Deep idle: drops everything except the day on screen, if any.
    public mutating func removeAll(except kept: CalendarDay? = nil) {
        days = days.filter { $0.key == kept }
        order.removeAll { $0 != kept }
    }
}
