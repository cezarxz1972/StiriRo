import Foundation

/// "Cine a dat primul": one story as every outlet published it, in publication order.
public struct StoryComparison: Hashable, Sendable {
    public struct Entry: Identifiable, Hashable, Sendable {
        public let article: Article
        /// Publication time; nil when the hour is unknown (no date, or only a day).
        public let publishedAt: Date?
        /// First to publish: a verified hour, with nobody earlier by more than a minute.
        public let isFirstToPublish: Bool
        /// Whole minutes after the first outlet (nil when the hour is unknown).
        public let minutesAfterFirst: Int?
        /// "14:12", "20 dec · 23:58" when the story spans midnight, or "Oră neverificată".
        public let timeText: String
        public let author: String?
        public let headline: String
        public let lead: String

        public var id: String { article.id }
        public var source: NewsSource { article.source }
        public var hasVerifiedTime: Bool { publishedAt != nil }

        /// "Primul", "+27 min", "+1 h 05 min", "+2 zile 3 h"; nil when the hour is unknown.
        public var deltaText: String? {
            if isFirstToPublish { return "Primul" }
            guard let minutes = minutesAfterFirst else { return nil }
            if minutes < 60 { return "+\(minutes) min" }
            if minutes < 24 * 60 { return "+\(minutes / 60) h" + (minutes % 60 == 0 ? "" : String(format: " %02d min", minutes % 60)) }
            let days = minutes / (24 * 60), hours = minutes % (24 * 60) / 60
            return "+\(days) \(days == 1 ? "zi" : "zile")" + (hours == 0 ? "" : " \(hours) h")
        }
    }

    public static let unverifiedText = "Oră neverificată"

    /// Earliest verified first; outlets without a verified hour last.
    public let entries: [Entry]

    public var sourceCount: Int { entries.count }
    public var first: [Entry] { entries.filter(\.isFirstToPublish) }

    /// "Acoperit de 5 surse · Primul: Digi24 la 14:12".
    public var summary: String {
        let covered = "Acoperit de \(sourceCount) surse"
        guard let winner = first.first else { return covered }
        let names = first.map(\.source.displayName)
        let who = names.count == 1 ? "Primul: \(names[0])" : "Primii: " + names.dropLast().joined(separator: ", ") + " și " + names[names.count - 1]
        return "\(covered) · \(who) la \(winner.timeText)"
    }

    /// Deterministic Markdown: a chronological table, then each outlet's lead and link.
    public func toMarkdown() -> String {
        func cell(_ text: String) -> String {
            Citation.escapeMarkdown(HeadlineCleaner.collapse(text)).replacingOccurrences(of: "|", with: "\\|")
        }
        var lines = ["## Comparație între redacții — Cine a dat primul", "", summary, "",
                     "| Nr. | Redacție | Ora | Diferență | Jurnalist | Titlu |", "| ---: | --- | --- | --- | --- | --- |"]
        for (index, entry) in entries.enumerated() {
            let link = Citation.markdownLink(entry.article, title: entry.headline).replacingOccurrences(of: "|", with: "\\|")
            lines.append("| \(index + 1) | \(cell(entry.source.displayName)) | \(entry.timeText) | \(entry.deltaText ?? "—") | \(cell(entry.author ?? "—")) | \(link) |")
        }
        for entry in entries {
            lines += ["", "**\(cell(entry.source.displayName))** (\(entry.timeText))"]
            if !entry.lead.isEmpty { lines += ["", "> " + Citation.escapeMarkdown(entry.lead)] }
            lines += ["", "<\(entry.article.url.absoluteString)>"]
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Builds the comparison from a cluster's articles. Pure; the app passes what it has learned
/// since (bylines, page dates, first paragraphs) through the closures.
public enum StoryComparisonBuilder {
    /// Outlets this close together count as a tie: feeds round to the minute.
    public static let tie: TimeInterval = 60

    /// nil when fewer than two outlets covered the story.
    public static func build(
        _ articles: [Article],
        author: (Article) -> String? = { $0.author },
        date: (Article) -> VerifiedDate? = { $0.hasVerifiedDate ? VerifiedDate(date: $0.publishedAt, precision: $0.effectiveDatePrecision) : nil },
        lead: (Article) -> String? = { _ in nil }
    ) -> StoryComparison? {
        // A date that only carries the day proves nothing about the hour.
        func time(_ article: Article) -> Date? {
            date(article).flatMap { $0.precision >= .minute ? $0.date : nil }
        }
        // One row per outlet: its earliest article with a known hour.
        var best: [NewsSource: (article: Article, time: Date?)] = [:]
        for article in articles {
            let candidate = (article: article, time: time(article))
            guard let current = best[article.source] else {
                best[article.source] = candidate
                continue
            }
            let isEarlier = switch (candidate.time, current.time) {
            case (let new?, let old?): new < old || (new == old && article.id < current.article.id)
            case (.some, nil): true
            default: false
            }
            if isEarlier { best[article.source] = candidate }
        }
        guard best.count >= 2 else { return nil }

        let rows = best.values.sorted { a, b in
            switch (a.time, b.time) {
            case (let x?, let y?) where x != y: x < y
            case (.some, nil): true
            case (nil, .some): false
            default: a.article.source.displayName < b.article.source.displayName
            }
        }
        let times = rows.compactMap(\.time)
        let start = times.first
        let spansDays = Set(times.map { CalendarDay(containing: $0) }).count > 1

        return StoryComparison(entries: rows.map { row in
            StoryComparison.Entry(
                article: row.article,
                publishedAt: row.time,
                isFirstToPublish: start.flatMap { start in row.time.map { $0.timeIntervalSince(start) <= tie } } ?? false,
                minutesAfterFirst: start.flatMap { start in row.time.map { minute($0) - minute(start) } },
                timeText: row.time.map { text($0, withDay: spansDays) } ?? StoryComparison.unverifiedText,
                author: author(row.article).flatMap(AuthorNormalizer.normalize),
                headline: HeadlineCleaner.collapse(row.article.title),
                lead: snippet(row.article.summary.isEmpty ? (lead(row.article) ?? "") : row.article.summary)
            )
        })
    }

    /// Minutes as printed on screen, so the difference always matches the two times shown.
    private static func minute(_ date: Date) -> Int { Int((date.timeIntervalSince1970 / 60).rounded(.down)) }

    static func text(_ date: Date, withDay: Bool) -> String {
        let clock = EditorialDate.clock(date)
        guard withDay else { return clock }
        let day = CalendarDay(containing: date)
        let months = ["ian", "feb", "mar", "apr", "mai", "iun", "iul", "aug", "sep", "oct", "noi", "dec"]
        return String(format: "%02d ", day.day) + months[day.month - 1] + " · " + clock
    }

    /// Two or three lines, cut at a word.
    static func snippet(_ text: String, limit: Int = 240) -> String {
        let clean = HTMLText.collapseWhitespace(text)
        guard clean.count > limit else { return clean }
        let cut = clean.prefix(limit)
        let head = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return head.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:–-")) + "…"
    }
}
