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

    public init(article: Article, precision: RomanianDateParser.Precision) {
        self.article = article
        self.precision = precision
    }
}

/// Pure merge/dedup/sort logic for the Latest wire. No editorial ranking: strictly newest first.
public enum LatestWire {
    /// - Parameters:
    ///   - candidates: RSS and listing items from all outlets (duplicates allowed).
    ///   - firstSeen: when each URL was first observed by the app; substitutes for a listing
    ///     time that has no seconds (or no time at all) when it falls inside that window.
    ///   - discovered: URLs that appeared between two refreshes a few minutes apart. Only for these
    ///     does the first-seen time stand in for an item that prints a day and no hour; on the
    ///     first load it would just be the moment the app was opened.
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
            // Keep the most precise timestamp; fill author / image / summary from the other copy.
            var winner = candidate.precision > existing.precision ? candidate : existing
            let other = candidate.precision > existing.precision ? existing : candidate
            if winner.article.author == nil || AuthorNormalizer.isDesk(winner.article.author ?? "") {
                winner.article = winner.article.withAuthor(other.article.author)
            }
            if winner.article.imageURL == nil { winner.article.imageURL = other.article.imageURL }
            best[id] = winner
        }
        let items = best.values.map { candidate -> WireItem in
            let published = min(candidate.article.publishedAt, now)
            var timestamp = published
            var hasTime = candidate.precision > .day
            if candidate.precision == .minute || (candidate.precision == .day && discovered.contains(candidate.article.id)), let seen = firstSeen[candidate.article.id], seen <= now {
                let window: TimeInterval = candidate.precision == .minute ? 60 : 24 * 3600
                let windowStart = candidate.precision == .minute ? published : startOfDay(published)
                if seen >= windowStart && seen < windowStart.addingTimeInterval(window) {
                    timestamp = seen
                    hasTime = true
                }
            }
            return WireItem(
                article: candidate.article,
                timestamp: timestamp,
                precision: candidate.precision,
                isNew: !previousIDs.isEmpty && !previousIDs.contains(candidate.article.id),
                hasTime: hasTime
            )
        }
        return sortNewestFirst(items)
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
