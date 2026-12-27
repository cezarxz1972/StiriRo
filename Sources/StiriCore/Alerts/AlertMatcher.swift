import Foundation

/// Decides which articles match the user's alert rules, and how to deliver them.
public enum AlertMatcher {
    /// Why an article matched: the first keyword found, or its watched outlet.
    public enum Reason: Hashable, Sendable {
        case keyword(String)
        case source(NewsSource)
    }

    /// Diacritic- and case-insensitive whole-word-prefix match of `keyword` in `text`
    /// ("guvern" finds "Guvernul"; "alerta meteo" finds "ALERTĂ METEO"; "taxa" misses "sintaxa").
    public static func contains(_ text: String, keyword: String) -> Bool {
        let needle = RomanianText.normalize(keyword).split(separator: " ").joined(separator: " ")
        guard !needle.isEmpty else { return false }
        let haystack = " " + RomanianText.normalize(text).split(separator: " ").joined(separator: " ") + " "
        return haystack.contains(" " + needle)
    }

    /// The reason `article` should notify under `settings`, or nil. Noise never notifies.
    public static func match(_ article: Article, settings: AlertSettings) -> Reason? {
        guard !article.isNoise else { return nil }
        let text = article.title + " " + article.summary
        let keyword = settings.normalizedKeywords.first { contains(text, keyword: $0) }
        let watched = settings.watchedSources.contains(article.source)
        switch settings.matchMode {
        case .keywordOrSource:
            if let keyword { return .keyword(keyword) }
            return watched ? .source(article.source) : nil
        case .keywordInSources:
            guard let keyword, settings.watchedSources.isEmpty || watched else { return nil }
            return .keyword(keyword)
        }
    }

    /// Matching articles worth notifying now: enabled rules, recent (published after alerts
    /// were enabled and within `maxAge`), one per canonical URL, newest first.
    public static func candidates(
        in articles: [Article],
        settings: AlertSettings,
        now: Date = .now,
        maxAge: TimeInterval = 3 * 3600
    ) -> [(article: Article, reason: Reason)] {
        guard settings.isEnabled, settings.hasRules else { return [] }
        var cutoff = now.addingTimeInterval(-maxAge)
        if let enabledAt = settings.enabledAt { cutoff = max(cutoff, enabledAt) }
        var seen = Set<String>()
        return articles
            .filter { $0.publishedAt >= cutoff && $0.publishedAt <= now.addingTimeInterval(600) }
            .sorted { ($0.publishedAt, $0.id) > ($1.publishedAt, $1.id) }
            .compactMap { article in
                guard seen.insert(article.id).inserted, let reason = match(article, settings: settings) else { return nil }
                return (article, reason)
            }
    }
}

/// What one evaluation delivers: up to `maxIndividual` single notifications, otherwise one
/// grouped summary ("5 știri noi pe subiectele tale").
public enum AlertDelivery: Hashable, Sendable {
    case none
    case individual([AlertItem])
    case summary(count: Int, items: [AlertItem])

    public static let maxIndividual = 3

    public static func plan(_ items: [AlertItem], maxIndividual: Int = AlertDelivery.maxIndividual) -> AlertDelivery {
        if items.isEmpty { return .none }
        return items.count <= maxIndividual ? .individual(items) : .summary(count: items.count, items: items)
    }

    /// "5 știri noi pe subiectele tale".
    public static func summaryTitle(count: Int) -> String {
        count == 1 ? "O știre nouă pe subiectele tale" : RomanianCount.format(count, one: "știre nouă", many: "știri noi") + " pe subiectele tale"
    }
}

/// One article chosen for a notification, with the reason shown as the subtitle.
public struct AlertItem: Hashable, Sendable {
    public let article: Article
    public let reason: AlertMatcher.Reason

    public init(article: Article, reason: AlertMatcher.Reason) {
        self.article = article
        self.reason = reason
    }

    /// "Cuvânt-cheie: buget" or "Sursă urmărită: Digi24".
    public var reasonText: String {
        switch reason {
        case .keyword(let keyword): "Cuvânt-cheie: \(keyword)"
        case .source(let source): "Sursă urmărită: \(source.displayName)"
        }
    }
}
