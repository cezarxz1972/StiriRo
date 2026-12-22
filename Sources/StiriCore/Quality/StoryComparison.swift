import Foundation

/// „Cine a dat primul & ce unghi are": the outlets covering one story in the order they
/// published, with how each one wrote it.
public struct StoryComparison: Sendable, Hashable {
    public struct Row: Sendable, Hashable, Identifiable {
        public let article: Article
        /// Publication time; nil when the hour is unknown (no date, or only a day).
        public let time: Date?
        /// "14:12", "20 dec · 23:58" when the story spans midnight, or "Oră neverificată".
        public let timeText: String
        public let author: String?
        /// First with a verified time, or within a minute of it (false for everyone when only one has it).
        public let isFirst: Bool
        /// Delay after the first outlet; nil for the first one and for unknown times.
        public let lag: TimeInterval?
        public let verdict: ClickbaitVerdict
        /// nil until the article's text is available locally.
        public let density: FactualDensity?

        public var id: String { article.id }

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

    /// Outlets this close together count as a tie: feeds round to the minute.
    public static let tie: TimeInterval = 60
    public static let unverifiedText = "Oră neverificată"

    public let rows: [Row]

    /// - Parameters:
    ///   - densities: of the texts read so far, by article id.
    ///   - dates: publication dates verified since (enrichment, Reader), by article id.
    ///   - authors: bylines learned since, by article id.
    public init(articles: [Article], densities: [String: FactualDensity] = [:], dates: [String: Date] = [:], authors: [String: String] = [:]) {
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
        let spansDays = Set(known.map { CalendarDay(containing: $0) }).count > 1
        rows = sorted.map { article in
            let time = date(article)
            let lag = first.flatMap { start in time.map { $0.timeIntervalSince(start) } }
            let isFirst = lag.map { $0 <= Self.tie } ?? false
            return Row(article: article, time: time, timeText: time.map { Self.text($0, withDay: spansDays) } ?? Self.unverifiedText,
                       author: (authors[article.id] ?? article.author).flatMap(AuthorNormalizer.normalize),
                       isFirst: isFirst, lag: isFirst ? nil : lag,
                       verdict: EditorialQualityAnalyzer.clickbait(title: article.title),
                       density: densities[article.id])
        }
    }

    static func text(_ date: Date, withDay: Bool) -> String {
        let clock = EditorialDate.clock(date)
        guard withDay else { return clock }
        let day = CalendarDay(containing: date)
        let months = ["ian", "feb", "mar", "apr", "mai", "iun", "iul", "aug", "sep", "oct", "noi", "dec"]
        return String(format: "%02d ", day.day) + months[day.month - 1] + " · " + clock
    }

    /// "Acoperit de 5 surse · Primul: Digi24 la 14:12".
    public var summary: String {
        let covered = "Acoperit de \(RomanianCount.format(Set(rows.map(\.article.source)).count, one: "sursă", many: "surse"))"
        let first = rows.filter(\.isFirst)
        guard let winner = first.first else { return covered }
        let names = first.map(\.article.source.displayName)
        let who = names.count == 1 ? "Primul: \(names[0])" : "Primii: " + names.dropLast().joined(separator: ", ") + " și " + names[names.count - 1]
        return "\(covered) · \(who) la \(winner.timeText)"
    }

    /// Deterministic Markdown: a chronological table, then each outlet's lead and link.
    public func toMarkdown() -> String {
        func cell(_ text: String) -> String {
            Citation.escapeMarkdown(HeadlineCleaner.collapse(text)).replacingOccurrences(of: "|", with: "\\|")
        }
        var lines = ["## Cine a dat primul", "", summary, "",
                     "| Nr. | Redacție | Ora | Diferență | Jurnalist | Titlu |", "| ---: | --- | --- | --- | --- | --- |"]
        for (index, row) in rows.enumerated() {
            let link = Citation.markdownLink(row.article, title: HeadlineCleaner.collapse(row.article.title)).replacingOccurrences(of: "|", with: "\\|")
            let delay = row.isFirst ? "Primul" : row.lagText ?? "—"
            lines.append("| \(index + 1) | \(cell(row.article.source.displayName)) | \(row.timeText) | \(delay) | \(cell(row.author ?? "—")) | \(link) |")
        }
        for row in rows {
            lines += ["", "**\(cell(row.article.source.displayName))** (\(row.timeText))"]
            if !row.article.summary.isEmpty { lines += ["", "> " + Citation.escapeMarkdown(HTMLText.collapseWhitespace(row.article.summary))] }
            lines += ["", "<\(row.article.url.absoluteString)>"]
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
