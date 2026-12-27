import Foundation

/// „Revista presei": a multi-select export of articles as an Excel-ready CSV, a self-contained
/// print-ready HTML page (macOS Print / Save as PDF) or a Markdown document.
public enum PressReviewExporter {
    public enum Format: String, CaseIterable, Sendable, Identifiable {
        case csv, html, markdown
        public var id: String { rawValue }

        public var fileExtension: String {
            switch self {
            case .csv: "csv"
            case .html: "html"
            case .markdown: "md"
            }
        }

        public var label: String {
            switch self {
            case .csv: "CSV (Excel)"
            case .html: "HTML / PDF"
            case .markdown: "Markdown"
            }
        }
    }

    /// How entries are laid out in the HTML and Markdown documents.
    public enum Layout: String, Sendable {
        /// Newest first, one list.
        case chronological
        /// One section per outlet, newest first inside.
        case bySource
    }

    public static let csvColumns = ["Data", "Ora", "Sursa", "Autor", "Categorie", "Titlu", "Rezumat", "Link"]

    /// The days a press review is about: today for the current news, the days of the stories
    /// themselves for an older edition (made today from the archive of 14 May 2012, it is the
    /// press review of 14 May 2012).
    static func days(of entries: [ExportEntry], now: Date) -> (first: CalendarDay, last: CalendarDay) {
        let today = CalendarDay(containing: now)
        let days = entries.lazy.map(\.article).filter(\.hasVerifiedDate).map { CalendarDay(containing: $0.publishedAt) }
        guard let last = days.max(), let first = days.min(), last < today.adding(days: -1) else { return (today, today) }
        return (first, last)
    }

    /// "luni, 14 mai 2012", or "12.05.2012 – 14.05.2012" for stories of several days.
    static func dayTitle(of entries: [ExportEntry], now: Date) -> String {
        let (first, last) = days(of: entries, now: now)
        return first == last ? EditorialDate.longDay(first) : "\(numericDay(first.start)) – \(numericDay(last.start))"
    }

    /// "NewsRO-Revista-Presei-2026-12-21.csv", with the days of the stories for an older edition.
    public static func fileName(_ format: Format, entries: [ExportEntry] = [], now: Date = .now) -> String {
        let (first, last) = days(of: entries, now: now)
        return "NewsRO-Revista-Presei-\(first == last ? first.iso : "\(first.iso)-\(last.iso)").\(format.fileExtension)"
    }

    public static func data(_ format: Format, entries: [ExportEntry], layout: Layout = .chronological, title: String = "Revista presei",
                            now: Date = .now) -> Data {
        switch format {
        case .csv: Data(csv(entries).utf8)
        case .html: Data(html(entries, layout: layout, title: title, now: now).utf8)
        case .markdown: Data(markdown(entries, layout: layout, title: title, now: now).utf8)
        }
    }

    // MARK: CSV

    /// RFC 4180 CSV (CRLF line ends, every field quoted when needed, quotes doubled) behind a
    /// UTF-8 byte order mark, so Excel on macOS and Windows opens ăâîșț correctly.
    public static func csv(_ entries: [ExportEntry], separator: Character = ",") -> String {
        var lines = [csvColumns.map { csvField($0, separator: separator) }.joined(separator: String(separator))]
        for entry in ordered(entries) {
            let article = entry.article
            let known = article.hasVerifiedDate
            let fields = [
                known ? numericDay(article.publishedAt) : "",
                known && article.effectiveDatePrecision >= .minute ? EditorialDate.clock(article.publishedAt) : "",
                article.source.displayName,
                AuthorNormalizer.normalize(entry.author) ?? "",
                article.category.displayName,
                HeadlineCleaner.collapse(article.title),
                HeadlineCleaner.collapse(HTMLText.plainText(article.summary)),
                article.url.absoluteString,
            ]
            lines.append(fields.map { csvField($0, separator: separator) }.joined(separator: String(separator)))
        }
        return "\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n"
    }

    /// A field quoted when it holds the separator, a quote, CR or LF (or edge spaces), with
    /// inner quotes doubled. A leading `=`, `+`, `-` or `@` is prefixed with `'` so Excel never
    /// evaluates a headline as a formula.
    public static func csvField(_ value: String, separator: Character = ",") -> String {
        var text = value
        if let first = text.first, "=+-@".contains(first), text.count > 1, !(first == "-" && text.dropFirst().first?.isWhitespace == true) {
            text = "'" + text
        }
        let needsQuotes = text.contains(separator) || text.contains("\"") || text.contains("\n") || text.contains("\r")
            || text.first == " " || text.last == " "
        guard needsQuotes else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    // MARK: HTML

    /// Self-contained editorial page: Apple-style system typography, header with date and count,
    /// entries (grouped by outlet or chronological) and `@media print` rules for Save as PDF.
    public static func html(_ entries: [ExportEntry], layout: Layout = .chronological, title: String = "Revista presei",
                            now: Date = .now) -> String {
        let sorted = ordered(entries)
        var body = ""
        switch layout {
        case .chronological:
            body += "<ol class=\"entries\">\n" + sorted.map(htmlEntry).joined() + "</ol>\n"
        case .bySource:
            for (source, group) in groupedBySource(sorted) {
                body += "<section class=\"source\">\n<h2>\(escapeHTML(source.displayName)) <span class=\"count\">\(group.count)</span></h2>\n"
                body += "<ol class=\"entries\">\n" + group.map(htmlEntry).joined() + "</ol>\n</section>\n"
            }
        }
        let count = RomanianCount.format(sorted.count, one: "articol", many: "articole")
        let day = dayTitle(of: sorted, now: now)
        return """
        <!DOCTYPE html>
        <html lang="ro">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escapeHTML(title)) — \(escapeHTML(day))</title>
        <style>
        :root { color-scheme: light dark; --ink: #1d1d1f; --muted: #6e6e73; --rule: #d2d2d7; --accent: #0071e3; --paper: #ffffff; }
        @media (prefers-color-scheme: dark) { :root { --ink: #f5f5f7; --muted: #a1a1a6; --rule: #424245; --accent: #2997ff; --paper: #1d1d1f; } }
        * { box-sizing: border-box; }
        body { margin: 0; background: var(--paper); color: var(--ink);
               font: 15px/1.5 -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", Helvetica, Arial, sans-serif;
               -webkit-font-smoothing: antialiased; }
        main { max-width: 760px; margin: 0 auto; padding: 48px 32px 64px; }
        header { border-bottom: 2px solid var(--ink); padding-bottom: 14px; margin-bottom: 28px; }
        header .kicker { text-transform: uppercase; letter-spacing: .08em; font-size: 12px; font-weight: 600; color: var(--muted); margin: 0; }
        h1 { font: 700 34px/1.15 -apple-system, BlinkMacSystemFont, "SF Pro Display", "Helvetica Neue", sans-serif; letter-spacing: -.02em; margin: 6px 0 4px; }
        header .meta { color: var(--muted); margin: 0; }
        h2 { font-size: 13px; text-transform: uppercase; letter-spacing: .06em; color: var(--muted); border-bottom: 1px solid var(--rule); padding-bottom: 6px; margin: 32px 0 8px; }
        h2 .count { font-weight: 400; }
        ol.entries { list-style: none; margin: 0; padding: 0; }
        li.entry { padding: 16px 0; border-bottom: 1px solid var(--rule); break-inside: avoid; page-break-inside: avoid; }
        .entry .byline { font-size: 12px; color: var(--muted); margin: 0 0 4px; font-variant-numeric: tabular-nums; }
        .entry .byline .source { font-weight: 600; color: var(--ink); }
        .entry h3 { font-size: 18px; line-height: 1.3; margin: 0 0 6px; letter-spacing: -.01em; }
        .entry h3 a { color: inherit; text-decoration: none; }
        .entry p.summary { margin: 0 0 6px; }
        .entry .link { font-size: 12px; color: var(--accent); word-break: break-all; text-decoration: none; }
        footer { margin-top: 32px; font-size: 12px; color: var(--muted); }
        @media print {
          :root { --ink: #000; --muted: #444; --rule: #bbb; --accent: #000; --paper: #fff; }
          @page { size: A4; margin: 16mm 14mm; }
          body { font-size: 10.5pt; }
          main { max-width: none; padding: 0; }
          h1 { font-size: 22pt; }
          .entry h3 { font-size: 12.5pt; }
          .entry h3 a::after { content: none; }
          h2 { break-after: avoid; page-break-after: avoid; }
        }
        </style>
        </head>
        <body>
        <main>
        <header>
        <p class="kicker">NewsRo</p>
        <h1>\(escapeHTML(title))</h1>
        <p class="meta">\(escapeHTML(day)) · \(escapeHTML(count))</p>
        </header>
        \(body)<footer>Generat local de NewsRo la \(escapeHTML(EditorialDate.numeric(now))).</footer>
        </main>
        </body>
        </html>

        """
    }

    private static func htmlEntry(_ entry: ExportEntry) -> String {
        let article = entry.article
        var byline = "<span class=\"source\">\(escapeHTML(article.source.displayName))</span>"
        if let author = AuthorNormalizer.normalize(entry.author) { byline += " · \(escapeHTML(author))" }
        if let date = dateText(article) { byline += " · \(escapeHTML(date))" }
        byline += " · \(escapeHTML(article.category.displayName))"
        let url = escapeHTML(article.url.absoluteString)
        var html = "<li class=\"entry\">\n<p class=\"byline\">\(byline)</p>\n"
        html += "<h3><a href=\"\(url)\">\(escapeHTML(HeadlineCleaner.collapse(article.title)))</a></h3>\n"
        let summary = HeadlineCleaner.collapse(HTMLText.plainText(article.summary))
        if !summary.isEmpty { html += "<p class=\"summary\">\(escapeHTML(summary))</p>\n" }
        html += "<a class=\"link\" href=\"\(url)\">\(url)</a>\n</li>\n"
        return html
    }

    public static func escapeHTML(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&#39;"
            default: result.append(character)
            }
        }
        return result
    }

    // MARK: Markdown

    public static func markdown(_ entries: [ExportEntry], layout: Layout = .chronological, title: String = "Revista presei",
                                now: Date = .now) -> String {
        let sorted = ordered(entries)
        var lines = ["# \(Citation.escapeMarkdown(title))", ""]
        lines.append("_\(dayTitle(of: sorted, now: now)) · "
                     + "\(RomanianCount.format(sorted.count, one: "articol", many: "articole")) · exportat din NewsRo_")
        func append(_ entry: ExportEntry, level: String) {
            let article = entry.article
            lines += ["", "\(level) \(Citation.markdownLink(article))", ""]
            var meta = ["**\(Citation.escapeMarkdown(article.source.displayName))**"]
            if let author = AuthorNormalizer.normalize(entry.author) { meta.append(Citation.escapeMarkdown(author)) }
            if let date = dateText(article) { meta.append(date) }
            meta.append(Citation.escapeMarkdown(article.category.displayName))
            lines.append(meta.joined(separator: " · "))
            let summary = HeadlineCleaner.collapse(HTMLText.plainText(article.summary))
            if !summary.isEmpty { lines += ["", "> \(Citation.escapeMarkdown(summary))"] }
        }
        switch layout {
        case .chronological:
            for entry in sorted { append(entry, level: "##") }
        case .bySource:
            for (source, group) in groupedBySource(sorted) {
                lines += ["", "## \(Citation.escapeMarkdown(source.displayName)) (\(group.count))"]
                for entry in group { append(entry, level: "###") }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Helpers

    /// Newest first; articles with an unknown date go last.
    static func ordered(_ entries: [ExportEntry]) -> [ExportEntry] {
        entries.sorted { a, b in
            if a.article.hasVerifiedDate != b.article.hasVerifiedDate { return a.article.hasVerifiedDate }
            if a.article.publishedAt != b.article.publishedAt { return a.article.publishedAt > b.article.publishedAt }
            return a.article.id < b.article.id
        }
    }

    /// Outlets in the order of their first (newest) entry.
    static func groupedBySource(_ entries: [ExportEntry]) -> [(NewsSource, [ExportEntry])] {
        var order: [NewsSource] = []
        var groups: [NewsSource: [ExportEntry]] = [:]
        for entry in entries {
            if groups[entry.article.source] == nil { order.append(entry.article.source) }
            groups[entry.article.source, default: []].append(entry)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    /// "21.12.2026".
    static func numericDay(_ date: Date) -> String {
        String(EditorialDate.numeric(date).prefix(10))
    }

    /// "21.12.2026 14:05", just the day when the time is an estimate, nil when unknown.
    static func dateText(_ article: Article) -> String? {
        guard article.hasVerifiedDate else { return nil }
        return article.effectiveDatePrecision >= .minute ? EditorialDate.numeric(article.publishedAt) : numericDay(article.publishedAt)
    }
}
