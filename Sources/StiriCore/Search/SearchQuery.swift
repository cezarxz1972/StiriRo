import Foundation

/// What the user typed plus the filter/sort controls above the results.
public struct SearchQuery: Hashable, Sendable {
    public enum MatchMode: String, CaseIterable, Sendable, Identifiable {
        case all, title, author
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .all: "Toate"
            case .title: "După titlu"
            case .author: "Autori"
            }
        }
    }

    public enum Sort: String, CaseIterable, Sendable, Identifiable {
        case relevance, newest, oldest
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .relevance: "Relevanță"
            case .newest: "Cele mai noi"
            case .oldest: "Cele mai vechi"
            }
        }
    }

    public var text: String
    public var mode: MatchMode
    public var sort: Sort
    /// Empty means "Toate sursele".
    public var sources: Set<NewsSource>
    /// Publication period ("Oricând" by default).
    public var period: ArchiveDateFilter
    /// "Doar video": only articles whose page carries a video.
    public var videoOnly: Bool
    /// Parts of the Știrile ProTV site (`ProTVEcosystemRegistry` ids); empty means all of it. Other
    /// outlets are not affected.
    public var subsites: Set<String>
    /// No word was typed on purpose: everything the period and the parts of the site hold is wanted
    /// ("decembrie 2014"). Without it an empty text finds nothing.
    public var isBrowsing: Bool

    public init(text: String, mode: MatchMode = .all, sort: Sort = .relevance, sources: Set<NewsSource> = [],
                period: ArchiveDateFilter = .allTime, videoOnly: Bool = false, subsites: Set<String> = [],
                isBrowsing: Bool = false) {
        self.text = text
        self.mode = mode
        self.sort = sort
        self.sources = sources
        self.period = period
        self.videoOnly = videoOnly
        self.subsites = subsites
        self.isBrowsing = isBrowsing
    }

    /// The words and match mode alone: whether an article is about the query, whatever the filters.
    public var wordsOnly: SearchQuery { SearchQuery(text: text, mode: mode, sort: sort, isBrowsing: isBrowsing) }

    public var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var isEmpty: Bool { trimmed.isEmpty && !isBrowsing }
    public var activeSources: [NewsSource] { sources.isEmpty ? NewsSource.allCases : NewsSource.allCases.filter(sources.contains) }
}

/// Diacritic- and case-insensitive matching and ranking over title, summary, author and source.
/// No date cutoff anywhere: a 2019 article matches exactly like one from this morning.
public enum SearchMatcher {
    /// Folded query words ("Știri Iași" → ["stiri", "iasi"]).
    public static func terms(_ text: String) -> [String] {
        RomanianText.normalize(text).split(separator: " ").map(String.init).filter { !$0.isEmpty }
    }

    /// Every term starts some word of already-folded `text` (page bodies, relevance checks).
    public static func containsAll(_ terms: [String], in folded: String) -> Bool {
        let words = Set(folded.split(separator: " ").map(String.init))
        return terms.allSatisfy { term in words.contains(term) || words.contains { $0.hasPrefix(term) } }
    }

    public static func matches(_ article: Article, query: SearchQuery) -> Bool {
        guard passesFilters(article, query: query) else { return false }
        return matchesWords(article, query: query)
    }

    /// Outlet, part of the Știrile ProTV site, period and "Doar video" (an unknown date is in no period but "Oricând").
    public static func passesFilters(_ article: Article, query: SearchQuery) -> Bool {
        guard query.sources.isEmpty || query.sources.contains(article.source) else { return false }
        guard query.period == .allTime || (article.hasVerifiedDate && query.period.contains(article.publishedAt)) else { return false }
        guard query.subsites.isEmpty || article.source != .protv || ProTVEcosystemRegistry.contains(article.url, in: query.subsites) else { return false }
        return !query.videoOnly || article.showsVideo
    }

    /// Every query word, whatever the filters say.
    public static func matchesWords(_ article: Article, query: SearchQuery) -> Bool {
        let terms = terms(query.text)
        guard !terms.isEmpty else { return query.isBrowsing }
        let words = fields(article, mode: query.mode).split(separator: " ")
        // Every query word must start some word of the article ("iohan" finds "Iohannis").
        return terms.allSatisfy { term in words.contains { $0.hasPrefix(term) } }
    }

    /// Higher is better: whole-phrase title hits, then title words, author, summary.
    public static func score(_ article: Article, query: SearchQuery) -> Double {
        let terms = terms(query.text)
        guard !terms.isEmpty else { return 0 }
        let title = RomanianText.normalize(article.title)
        let author = RomanianText.normalize(article.author ?? "")
        let summary = RomanianText.normalize(article.summary)
        let phrase = terms.joined(separator: " ")
        var score = 0.0
        if title.contains(phrase) { score += 6 }
        if author.contains(phrase) { score += 5 }
        for term in terms {
            if title.contains(term) { score += 2 }
            if author.contains(term) { score += 1.5 }
            if summary.contains(term) { score += 0.5 }
        }
        return score
    }

    /// - Parameter date: what a story is placed by; its publication time unless said otherwise.
    public static func sorted(_ articles: [Article], query: SearchQuery, by date: (Article) -> Date = \.publishedAt) -> [Article] {
        let dated = articles.map { (article: $0, date: date($0)) }
        switch query.sort {
        case .newest:
            return dated.sorted { ($0.date, $0.article.id) > ($1.date, $1.article.id) }.map(\.article)
        case .oldest:
            return dated.sorted { ($0.date, $0.article.id) < ($1.date, $1.article.id) }.map(\.article)
        case .relevance:
            return dated.map { ($0, score($0.article, query: query)) }
                .sorted { a, b in
                    if a.1 != b.1 { return a.1 > b.1 }
                    return a.0.date > b.0.date
                }
                .map(\.0.article)
        }
    }

    /// Local results first (instant), remote merged in, deduplicated by canonical URL.
    /// A remote copy fills in a missing author/image on the local one, and a real headline
    /// replaces a slug placeholder.
    public static func merge(local: [Article], remote: [Article]) -> [Article] {
        var order: [String] = []
        var byID: [String: Article] = [:]
        for article in local + remote {
            if let existing = byID[article.id] {
                byID[article.id] = existing.merged(with: article)
            } else {
                order.append(article.id)
                byID[article.id] = article
            }
        }
        return order.compactMap { byID[$0] }
    }

    private static func fields(_ article: Article, mode: SearchQuery.MatchMode) -> String {
        switch mode {
        case .title:
            RomanianText.normalize(article.title)
        case .author:
            RomanianText.normalize(article.author ?? "")
        case .all:
            RomanianText.normalize([article.title, article.summary, article.author ?? "", article.source.displayName].joined(separator: " "))
        }
    }
}
