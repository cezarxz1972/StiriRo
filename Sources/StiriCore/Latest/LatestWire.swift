import Foundation

/// One row of the chronological "Latest" wire.
public struct WireItem: Identifiable, Hashable, Sendable {
    public var article: Article
    /// Exact publication time used for ordering (to the second when the outlet gives seconds).
    public var timestamp: Date
    public var precision: RomanianDateParser.Precision
    /// Arrived since the previous refresh ("NOU").
    public var isNew: Bool
    /// false when only the day is known: `timestamp` is then a sort key, never shown as a time.
    public var hasTime = true

    public var id: String { article.id }
}

/// A candidate from one fetch layer (RSS or listing page) before merging.
public struct WireCandidate: Sendable {
    public var article: Article
    public var precision: RomanianDateParser.Precision
    /// Read from an HTML page rather than from a feed, a sitemap or an API. A card's date depends
    /// on the page layout, so it never overrules the time those give.
    public var isFromPage: Bool

    public init(article: Article, precision: RomanianDateParser.Precision, isFromPage: Bool = false) {
        self.article = article
        self.precision = precision
        self.isFromPage = isFromPage
    }

    /// Order of trust: a real time from a feed, a real time from a page, then a bare day.
    var trust: Int { precision > .day ? (isFromPage ? 0 : 10) + precision.rawValue : -1 }
}

/// Pure merge/dedup/sort logic for the Latest wire. No editorial ranking: strictly newest first.
public enum LatestWire {
    /// - Parameters:
    ///   - candidates: RSS and listing items from all outlets (duplicates allowed).
    ///   - firstSeen: when each URL was first observed by the app; substitutes for a listing
    ///     time that has no seconds when it falls inside that minute.
    ///   - discovered: URLs that appeared between two refreshes a few minutes apart. An item that
    ///     prints a day and no hour is placed by that moment until its page is read, but the
    ///     moment is never shown as its time: outlets also bring old stories back on the page.
    ///   - previousIDs: ids shown after the previous refresh; anything else is "NOU". Empty
    ///     on the first load, when nothing is marked new.
    public static func merge(
        _ candidates: [WireCandidate],
        firstSeen: [String: Date],
        discovered: Set<String> = [],
        previousIDs: Set<String>,
        now: Date = .now
    ) -> [WireItem] {
        var best: [String: WireCandidate] = [:]
        for candidate in candidates {
            let id = dedupeKey(candidate.article)
            guard let existing = best[id] else {
                best[id] = candidate
                continue
            }
            // Keep the most trustworthy time; fill author / image from the other copy. Between two
            // equally good times the earlier one is the publication, the later one an edit.
            let takesNew = candidate.trust != existing.trust ? candidate.trust > existing.trust
                : candidate.precision > .day && candidate.article.publishedAt < existing.article.publishedAt
            var winner = takesNew ? candidate : existing
            let other = takesNew ? existing : candidate
            winner.article = winner.article.withOutletUpdate(other.article.outletUpdatedAt)
            if other.trust == winner.trust, other.precision > .day { winner.article = winner.article.withOutletUpdate(other.article.publishedAt) }
            if winner.article.author == nil || AuthorNormalizer.isDesk(winner.article.author ?? "") {
                winner.article = winner.article.withAuthor(other.article.author)
            }
            if winner.article.imageURL == nil { winner.article.imageURL = other.article.imageURL }
            best[id] = winner
        }
        let items = best.values.map { candidate -> WireItem in
            let published = min(candidate.article.publishedAt, now)
            // The outlet's page printed no date at all (its feed and its list failed, and only the
            // generic parser found something): the row waits at the end until its page is read.
            // Placed by the moment it was found, a two-day-old story would open the list.
            let isUndated = !candidate.article.hasVerifiedDate && candidate.article.outletUpdatedAt == nil
            var timestamp = isUndated ? .distantPast : published
            let hasTime = candidate.precision > .day
            if !isUndated, candidate.precision == .minute || (candidate.precision == .day && discovered.contains(candidate.article.id)), let seen = firstSeen[candidate.article.id], seen <= now {
                let window: TimeInterval = candidate.precision == .minute ? 60 : 24 * 3600
                let windowStart = candidate.precision == .minute ? published : startOfDay(published)
                if seen >= windowStart && seen < windowStart.addingTimeInterval(window) {
                    timestamp = seen
                }
            }
            var article = candidate.article
            // A built-in outlet always prints the hour on the article page: read it there instead
            // of showing a bare day (or, for a story listed late, the wrong place in the list).
            if !hasTime, article.source.isBuiltIn { article.datePrecision = .unknown }
            return WireItem(
                article: article,
                timestamp: timestamp,
                precision: candidate.precision,
                // A story brought back on the page after a day is not news.
                isNew: !previousIDs.isEmpty && !previousIDs.contains(candidate.article.id) && now.timeIntervalSince(timestamp) < 24 * 3600,
                hasTime: hasTime
            )
        }
        return sortNewestFirst(items)
    }

    /// The rows with better copies of their articles (dates known from the store or read from the
    /// page), each at the place its publication time gives it.
    public static func applying(_ articles: [String: Article], to items: [WireItem]) -> [WireItem] {
        sortNewestFirst(items.map { item in
            guard let article = articles[item.id] else { return item }
            var copy = item
            copy.article = article
            if article.effectiveDatePrecision > .day {
                // Within the same minute the row keeps its first-seen second.
                if !item.hasTime || abs(article.publishedAt.timeIntervalSince(item.timestamp)) >= 60 { copy.timestamp = article.publishedAt }
                copy.hasTime = true
            } else if article.hasVerifiedDate, item.timestamp == .distantPast {
                copy.timestamp = article.publishedAt
            }
            return copy
        })
    }

    /// Canonical URL, except that a long, specific slug identifies the article across section
    /// paths: Știrile ProTV publishes the same story as `/stiri/actualitate/<slug>.html` in RSS
    /// and `/stiri/social/<slug>.html` in its listing, which would show it twice.
    static func dedupeKey(_ article: Article) -> String {
        let slug = URLCanonicalizer.slug(of: article.url)
        guard slug.count >= 24, slug.contains("-") else { return article.id }
        return "\(article.source.rawValue)|\(slug)"
    }

    public static func sortNewestFirst(_ items: [WireItem]) -> [WireItem] {
        items.sorted { a, b in
            if a.timestamp != b.timestamp { return a.timestamp > b.timestamp }
            return a.id < b.id
        }
    }

    private static func startOfDay(_ date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = RomanianDateParser.timeZone
        return calendar.startOfDay(for: date)
    }
}
