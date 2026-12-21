import Foundation

/// „Cine a dat primul & ce unghi are": the outlets covering one story in the order they
/// published, with how each one wrote it.
public struct StoryComparison: Sendable, Hashable {
    public struct Row: Sendable, Hashable, Identifiable {
        public let article: Article
        /// First with a verified time (false for everyone when only one has it).
        public let isFirst: Bool
        /// Delay after the first outlet; nil for the first one and for unknown times.
        public let lag: TimeInterval?
        public let verdict: ClickbaitVerdict
        /// nil until the article's text is available locally.
        public let density: FactualDensity?

        public var id: String { article.id }

        public init(article: Article, isFirst: Bool, lag: TimeInterval?, verdict: ClickbaitVerdict, density: FactualDensity?) {
            self.article = article
            self.isFirst = isFirst
            self.lag = lag
            self.verdict = verdict
            self.density = density
        }

        /// "+12 min", "+1 h 05 min", "+2 zile".
        public var lagText: String? {
            guard let lag else { return nil }
            let minutes = Int((lag / 60).rounded())
            if minutes < 1 { return "+<1 min" }
            if minutes < 60 { return "+\(minutes) min" }
            if minutes < 24 * 60 {
                let rest = minutes % 60
                return rest == 0 ? "+\(minutes / 60) h" : "+\(minutes / 60) h \(rest < 10 ? "0" : "")\(rest) min"
            }
            return "+" + RomanianCount.format(minutes / (24 * 60), one: "zi", many: "zile")
        }

        /// "420 cuv."
        public var wordText: String? { density.map { "\($0.wordCount) cuv." } }

        /// "3 citate"; nil when unknown or none.
        public var quoteText: String? {
            guard let count = density?.quoteCount, count > 0 else { return nil }
            return RomanianCount.format(count, one: "citat", many: "citate")
        }

        /// The one label worth a pill: "Clickbait", "Documentat", "Scurt".
        public var badge: Badge? {
            if verdict.isLikelyClickbait { return .clickbait }
            switch density?.level {
            case .documented: return .documented
            case .brief: return .brief
            default: return nil
            }
        }
    }

    public enum Badge: String, Sendable, Hashable {
        case clickbait = "Clickbait", documented = "Documentat", brief = "Scurt"
    }

    public let rows: [Row]

    /// - Parameters:
    ///   - densities: of the texts read so far, by article id.
    ///   - dates: publication dates verified since (enrichment, Reader), by article id.
    public init(articles: [Article], densities: [String: FactualDensity] = [:], dates: [String: Date] = [:]) {
        func date(_ article: Article) -> Date? {
            if let known = dates[article.id] { return known }
            // A day alone cannot say who was first.
            return article.effectiveDatePrecision > .day ? article.publishedAt : nil
        }
        var seen = Set<String>()
        let sorted = articles.filter { seen.insert($0.id).inserted }.sorted { a, b in
            switch (date(a), date(b)) {
            case (let x?, let y?): x != y ? x < y : a.id < b.id
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): a.id < b.id
            }
        }
        let known = sorted.compactMap(date)
        let first = known.count >= 2 ? known[0] : nil
        rows = sorted.enumerated().map { index, article in
            let isFirst = first != nil && index == 0
            return Row(article: article, isFirst: isFirst, lag: isFirst ? nil : first.flatMap { start in date(article).map { $0.timeIntervalSince(start) } },
                       verdict: EditorialQualityAnalyzer.clickbait(title: article.title, summary: article.summary),
                       density: densities[article.id])
        }
    }
}
