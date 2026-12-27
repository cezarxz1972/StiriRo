import Foundation

/// A multi-day story timeline ("Evoluția subiectului" / "Cronologie").
public struct StoryTimeline: Sendable, Hashable {
    public init(query: String, days: [Day], order: Order) {
        self.query = query
        self.days = days
        self.order = order
    }

    public enum Order: String, CaseIterable, Sendable, Identifiable {
        case newestFirst, oldestFirst
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .newestFirst: "Cele mai noi întâi"
            case .oldestFirst: "Cele mai vechi întâi"
            }
        }
    }

    /// Articles of one story published within one Bucharest calendar day.
    public struct Cluster: Sendable, Hashable, Identifiable {
        public var articles: [Article]
        public var id: String { articles.first?.id ?? "" }
        /// Earliest article of the cluster (who published first).
        public var lead: Article { articles[0] }
        public var sources: [NewsSource] {
            var seen = Set<NewsSource>()
            return articles.map(\.source).filter { seen.insert($0).inserted }
        }
    }

    public struct Day: Sendable, Hashable, Identifiable {
        public var day: CalendarDay
        public var clusters: [Cluster]
        public var id: String { day.iso }
        public var articleCount: Int { clusters.reduce(0) { $0 + $1.articles.count } }
    }

    public var query: String
    public var days: [Day]
    public var order: Order
    /// Articles behind the timeline (after the cap).
    /// More stories match than a timeline holds.
    public var isTruncated = false

    public var articleCount: Int { days.reduce(0) { $0 + $1.articleCount } }
    /// "3 zile · 14 articole".
    public var summary: String {
        RomanianCount.format(days.count, one: "zi", many: "zile") + " · " + RomanianCount.format(articleCount, one: "articol", many: "articole")
    }
}

/// Groups search hits into a chronological multi-day timeline: Bucharest calendar days (newest or
/// oldest first), and within a day the same story from several outlets as one cluster, ordered
/// by time. Pure and bounded: it works on the capped result list only.
public enum StoryTimelineBuilder {
    /// Most articles ever placed on a timeline (the SQLite query is capped the same way).
    public static let defaultLimit = 200

    public static func build(_ articles: [Article], query: String, order: StoryTimeline.Order = .newestFirst,
                             clusterer: StoryClusterer = StoryClusterer()) -> StoryTimeline {
        // An unknown publication date cannot be placed on a day.
        let dated = clusterer.deduplicate(articles.filter(\.hasVerifiedDate))
        var byDay: [CalendarDay: [Article]] = [:]
        for article in dated { byDay[CalendarDay(containing: article.publishedAt), default: []].append(article) }

        var days: [StoryTimeline.Day] = byDay.map { day, articles in
            let clusters = clusterer.cluster(articles).map { group in
                StoryTimeline.Cluster(articles: group.sorted(by: chronological))
            }
            // Within a day the reading order follows the day order (morning first when oldest first).
            let sorted = clusters.sorted { a, b in
                order == .oldestFirst ? chronological(a.lead, b.lead) : chronological(b.lead, a.lead)
            }
            return StoryTimeline.Day(day: day, clusters: sorted)
        }
        days.sort { order == .oldestFirst ? $0.day < $1.day : $0.day > $1.day }
        return StoryTimeline(query: query, days: days, order: order)
    }

    /// Same timeline in the other order, without querying again.
    public static func reordered(_ timeline: StoryTimeline, to order: StoryTimeline.Order) -> StoryTimeline {
        guard timeline.order != order else { return timeline }
        let articles = timeline.days.flatMap { $0.clusters.flatMap(\.articles) }
        var result = build(articles, query: timeline.query, order: order)
        result.isTruncated = timeline.isTruncated
        return result
    }

    private static func chronological(_ a: Article, _ b: Article) -> Bool {
        a.publishedAt != b.publishedAt ? a.publishedAt < b.publishedAt : a.id < b.id
    }
}

/// The core topic of an article for "Evoluția subiectului": named entities and distinctive words
/// of its headline (diacritic-folded), most specific first.
public enum StoryTopic {
    public static let maxKeywords = 4

    /// Headline words worth searching: capitalized names first (not the sentence's first word
    /// unless it is clearly a name), then longer content words; stopwords, numbers and filler
    /// ("VIDEO", "UPDATE") are dropped.
    public static func keywords(for article: Article) -> [String] {
        keywords(title: HeadlineCleaner.collapse(article.title))
    }

    public static func keywords(title: String) -> [String] {
        let rawWords = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" }).map(String.init)
        var entities: [String] = []
        var content: [String] = []
        for (position, word) in rawWords.enumerated() {
            let folded = RomanianText.normalize(word).trimmingCharacters(in: .whitespaces)
            guard folded.count >= 3, !RomanianText.stopwords.contains(folded), !folded.allSatisfy(\.isNumber),
                  !folded.contains(" ") else { continue }
            let letters = word.filter(\.isLetter)
            let isAllCaps = letters.count >= 2 && letters.allSatisfy(\.isUppercase)
            // An all-caps headline word is either an acronym (PSD, ANAF) or a shouted label.
            if isAllCaps && letters.count > 5 { continue }
            if (word.first?.isUppercase == true && position > 0) || (isAllCaps && letters.count <= 5) {
                if !entities.contains(folded) { entities.append(folded) }
            } else if folded.count >= 5, !content.contains(folded) {
                content.append(folded)
            }
        }
        let longest = content.enumerated().sorted { a, b in
            a.element.count != b.element.count ? a.element.count > b.element.count : a.offset < b.offset
        }.map(\.element)
        return Array((entities + longest).prefix(maxKeywords))
    }

    /// FTS5 expression asking for at least two of the keywords (any one when there is only
    /// one), each as a prefix so inflections match ("bugetul" ~ "bugetului").
    public static func matchExpression(_ keywords: [String]) -> String? {
        let terms = keywords.map { $0.replacingOccurrences(of: "\"", with: "") }.filter { !$0.isEmpty }.map { "\"\(stem($0))\"*" }
        guard !terms.isEmpty else { return nil }
        guard terms.count > 1 else { return terms[0] }
        var pairs: [String] = []
        for i in terms.indices {
            for j in terms.indices where j > i { pairs.append("(\(terms[i]) AND \(terms[j]))") }
        }
        return pairs.joined(separator: " OR ")
    }

    /// Prefix stem for FTS: Romanian inflects through suffixes, so long words drop their last
    /// letters ("guvernului" → "guvern").
    static func stem(_ word: String) -> String {
        word.count > 7 ? String(word.prefix(max(6, word.count - 3))) : word
    }
}

extension ArticleStore {
    /// Bounded FTS5 query for a timeline: every stored date, at most `limit` matches, never
    /// loading the whole index. `text` is a user search (all words must match, like the search
    /// field); `keywords` is an article's topic (any two of them must match, headline and summary
    /// only). When more stories match, the ones closest to `moment` are kept (the newest without
    /// one), so the timeline of a story from 2012 is about 2012.
    public func timelineArticles(text: String? = nil, keywords: [String] = [], limit: Int = StoryTimelineBuilder.defaultLimit,
                                 order: StoryTimeline.Order = .newestFirst, around moment: Date? = nil) -> [Article] {
        let capped = max(1, min(limit, 500))
        if let text, !SearchMatcher.terms(text).isEmpty {
            return searchIndex(SearchQuery(text: text, sort: order == .oldestFirst ? .oldest : .newest), limit: capped).map(\.article)
        }
        guard let expression = StoryTopic.matchExpression(keywords) else { return [] }
        let match = "{title_norm summary_norm} : (\(expression))"
        let decoder = decoder
        let rows = (try? db.query(
            """
            SELECT c.json FROM articles_fts f JOIN catalog c ON c.rowid = f.rowid
            WHERE articles_fts MATCH ? ORDER BY abs(c.published - ?) LIMIT ?
            """,
            [.text(match), .double((moment ?? .distantFuture).timeIntervalSince1970), .double(Double(capped))]
        ) { row in row.blob(0).flatMap { try? decoder.decode(Article.self, from: $0) } }) ?? []
        return applyingRevisions(applyingAuthors(rows))
    }

    /// The timeline of an open article's core topic (it is always part of its own timeline).
    public func timeline(for article: Article, order: StoryTimeline.Order = .newestFirst,
                         limit: Int = StoryTimelineBuilder.defaultLimit) -> StoryTimeline {
        let keywords = StoryTopic.keywords(for: article)
        var articles = timelineArticles(keywords: keywords, limit: limit, around: article.hasVerifiedDate ? article.publishedAt : nil)
        let isTruncated = articles.count >= limit
        if !articles.contains(where: { $0.id == article.id }) { articles.append(article) }
        var result = StoryTimelineBuilder.build(articles, query: keywords.joined(separator: " "), order: order)
        result.isTruncated = isTruncated
        return result
    }

    /// The timeline of a search with its filters (outlet, period, author, "Doar video"). When
    /// more than `limit` stories match, it begins with the first ones in the chosen order.
    public func timeline(search query: SearchQuery, order: StoryTimeline.Order = .newestFirst,
                         limit: Int = StoryTimelineBuilder.defaultLimit) -> StoryTimeline {
        var dated = query
        dated.sort = order == .oldestFirst ? .oldest : .newest
        let articles = searchIndex(dated, limit: max(1, min(limit, 500))).map(\.article)
        var result = StoryTimelineBuilder.build(articles, query: query.trimmed, order: order)
        result.isTruncated = articles.count >= limit
        return result
    }

    /// The timeline of a typed search.
    public func timeline(search text: String, order: StoryTimeline.Order = .newestFirst,
                         limit: Int = StoryTimelineBuilder.defaultLimit) -> StoryTimeline {
        timeline(search: SearchQuery(text: text), order: order, limit: limit)
    }
}
