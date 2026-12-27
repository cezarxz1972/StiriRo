import Foundation

/// Bucharest-time formatting for citations and exports, independent of the Mac's locale.
public enum EditorialDate {
    static var calendar: Calendar { CalendarDay.calendar }

    public static func hour(_ date: Date) -> Int { calendar.component(.hour, from: date) }

    /// "14:05".
    public static func clock(_ date: Date) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// "13.12.2026 14:05".
    public static func numeric(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(format: "%02d.%02d.%04d %02d:%02d", parts.day ?? 0, parts.month ?? 0, parts.year ?? 0, parts.hour ?? 0, parts.minute ?? 0)
    }

    /// The same for a date of which maybe only the day is known ("13.12.2026", never a made-up
    /// 12:00); nil when it is not known at all.
    public static func numeric(_ verified: VerifiedDate?) -> String? {
        guard let verified, verified.precision != .unknown else { return nil }
        let text = numeric(verified.date)
        return verified.precision == .day ? String(text.prefix(10)) : text
    }

    static let weekdayNames = ["Duminică", "Luni", "Marți", "Miercuri", "Joi", "Vineri", "Sâmbătă"]

    /// "Duminică, 13 decembrie 2026".
    public static func longDay(_ day: CalendarDay) -> String {
        "\(weekdayNames[(day.weekday - 1) % 7]), \(day.day) \(CalendarDay.monthNames[day.month - 1]) \(day.year)"
    }
}

/// Editorial citations and Markdown export for documentation work.
public enum Citation {
    /// `Titlu — Autor, Sursă (DD.MM.YYYY HH:mm) | https://…` (what is not known is left out).
    public static func reference(_ article: Article, author: String?, title: String? = nil, date: VerifiedDate? = nil) -> String {
        let headline = HeadlineCleaner.collapse(title ?? article.title)
        var credit = article.source.displayName
        if let author = AuthorNormalizer.normalize(author), !author.isEmpty { credit = "\(author), \(credit)" }
        return "\(headline) — \(credit)\(moment(date ?? article.verifiedDate)) | \(article.url.absoluteString)"
    }

    static func moment(_ date: VerifiedDate?) -> String { EditorialDate.numeric(date).map { " (\($0))" } ?? "" }

    /// `[Titlu](URL)` with brackets escaped and parentheses in the URL percent-encoded.
    public static func markdownLink(_ article: Article, title: String? = nil) -> String {
        let headline = escapeMarkdown(HeadlineCleaner.collapse(title ?? article.title))
        let url = article.url.absoluteString
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
            .replacingOccurrences(of: " ", with: "%20")
        return "[\(headline)](\(url))"
    }

    /// Escapes the characters that would break inline Markdown: `\`, `[`, `]`, `*`, `_`, backtick.
    public static func escapeMarkdown(_ text: String) -> String {
        var result = ""
        for character in text {
            if "\\[]*_`".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    /// Plain-text article: title, byline, link, then the body (or the summary when no body).
    public static func cleanText(_ article: Article, author: String?, content: ExtractedArticle?) -> String {
        var lines = [HeadlineCleaner.collapse(content?.title ?? article.title)]
        var byline = [article.source.displayName] + [EditorialDate.numeric(content?.verifiedDate ?? article.verifiedDate)].compactMap { $0 }
        if let author = AuthorNormalizer.normalize(author) { byline.insert(author, at: 0) }
        lines.append(byline.joined(separator: ", "))
        lines.append(article.url.absoluteString)
        lines.append("")
        let blocks = content?.blocks ?? []
        let body: [String] = blocks.compactMap { block in
            switch block {
            case .paragraph(let text): HeadlineCleaner.collapse(text)
            case .heading(let text): HeadlineCleaner.collapse(text).uppercased(with: Locale(identifier: "ro_RO"))
            case .quote(let text): "„\(HeadlineCleaner.collapse(text))”"
            case .listItem(let text): "• " + HeadlineCleaner.collapse(text)
            case .image: nil
            case .table(let headers, let rows):
                ((headers.isEmpty ? [] : [headers]) + rows).map { $0.joined(separator: "\t") }.joined(separator: "\n")
            case .callout(let title, let lines): ((title.map { [$0] } ?? []) + lines).joined(separator: "\n")
            case .embedCard(let platform, let title, let excerpt, let url):
                "[\(platform.displayName)] " + [title, excerpt, url.absoluteString].filter { !$0.isEmpty }.joined(separator: " · ")
            }
        }.filter { !$0.isEmpty }
        if body.isEmpty {
            lines.append(HeadlineCleaner.collapse(article.summary))
        } else {
            lines.append(body.joined(separator: "\n\n"))
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }
}

/// One article in a Markdown export, with the byline resolved by the app.
public struct ExportEntry: Sendable, Hashable {
    public let article: Article
    public let author: String?
    /// When it was saved / read, if relevant.
    public let date: Date?

    public init(article: Article, author: String?, date: Date? = nil) {
        self.article = article
        self.author = author
        self.date = date
    }
}

public enum MarkdownExporter {
    /// A structured `.md` document: per article title, source, author, exact date, summary, URL.
    public static func collection(title: String, entries: [ExportEntry], dateLabel: String = "Salvat", now: Date = .now) -> String {
        var lines = ["# \(escape(title))", ""]
        let count = RomanianCount.format(entries.count, one: "articol", many: "articole")
        lines.append("_Exportat din NewsRo la \(EditorialDate.numeric(now)) · \(count)_")
        for entry in entries {
            let article = entry.article
            lines += ["", "## \(escape(HeadlineCleaner.collapse(article.title)))", ""]
            lines.append("- **Sursă:** \(article.source.displayName)")
            if let author = AuthorNormalizer.normalize(entry.author) { lines.append("- **Autor:** \(escape(author))") }
            if let published = EditorialDate.numeric(article.verifiedDate) { lines.append("- **Data:** \(published)") }
            if let date = entry.date { lines.append("- **\(dateLabel):** \(EditorialDate.numeric(date))") }
            lines.append("- **Link:** <\(article.url.absoluteString)>")
            let summary = HeadlineCleaner.collapse(article.summary)
            if !summary.isEmpty { lines += ["", "> \(escape(summary))"] }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Safe file name: "Briefing NewsRo 2026-12-13 Dimineata.md".
    public static func fileName(_ base: String) -> String {
        let cleaned = base.map { "/:\\?%*|\"<>".contains($0) ? "-" : $0 }
        return String(cleaned).trimmingCharacters(in: .whitespaces) + ".md"
    }

    private static func escape(_ text: String) -> String { Citation.escapeMarkdown(text) }
}
