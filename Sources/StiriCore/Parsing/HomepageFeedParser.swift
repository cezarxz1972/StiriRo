import Foundation

/// Builds feed items from an outlet's homepage when it has no usable RSS (Agerpres).
///
/// For each article link: the title is the longest anchor text pointing at it, the
/// image comes from `HomepageImageParser`, the date from a "DD-MM-YYYY HH:MM" stamp in
/// the article's span (falling back to the date in the URL), and the summary from the
/// first paragraph in the span.
public enum HomepageFeedParser {
    public static func items(html: String, source: NewsSource, now: Date = .now) -> [RSSItem] {
        let spans = ArticleSpans(html: html, source: source)
        let images = HomepageImageParser.images(html: html, source: source)
        let titles = anchorTitles(html: html, source: source)
        let titleLocations = titles.mapValues(\.location)
        var items: [RSSItem] = []
        for article in spans.articles {
            guard let title = titles[article.url]?.text, title.count >= 15 else { continue }
            // Prefer the span holding the headline itself: tickers and "most read" lists repeat
            // links far from the card that owns the summary and date.
            let headline = titleLocations[article.url]
            let ranges = article.ranges.filter { range in headline.map(range.contains) ?? true }
            let texts = (ranges.isEmpty ? article.ranges : ranges).map { html[$0] }
            var item = RSSItem()
            item.title = title
            item.link = article.url
            item.guid = article.url
            item.description = texts.lazy.compactMap(firstParagraph).first ?? ""
            item.imageURL = images[article.slug]?.absoluteString
            item.pubDate = stamp(of: ranges.isEmpty ? article.ranges : ranges, in: html) ?? urlDate(article.url) ?? ""
            item.category = section(of: article.url) ?? ""
            items.append(item)
        }
        return items
    }

    /// The stamp printed in the article's own card, after its link or just before it.
    private static func stamp(of ranges: [Range<String.Index>], in html: String) -> String? {
        ranges.lazy.compactMap { range in
            if let own = stampDate(in: CardBoundary.ownText(html[range])) { return own }
            let start = html.index(range.lowerBound, offsetBy: -400, limitedBy: html.startIndex) ?? html.startIndex
            return stampDate(in: html[CardBoundary.start(before: range.lowerBound, in: html[start..<range.lowerBound])..<range.lowerBound])
        }.first
    }

    /// Longest visible text of any `<a href="URL">…</a>` and where it is, keyed by absolute URL.
    static func anchorTitles(html: String, source: NewsSource) -> [String: (text: String, location: String.Index)] {
        var titles: [String: (text: String, location: String.Index)] = [:]
        var headings = Set<String>()
        for match in html.matches(of: /<a\b[^>]*href="([^"]+)"[^>]*>(.*?)<\/a>/.dotMatchesNewlines()) {
            guard let url = URL(string: String(match.output.1), relativeTo: source.homepageURL)?.absoluteURL else { continue }
            // Widgets glue the time onto the headline ("21:55 Titlu", "Titlu 21:37").
            let inner = match.output.2
            // A whole card inside one link (Știrile ProTV) also holds the photo credit and the
            // date: its heading is the headline, and no longer text replaces it.
            if let heading = inner.firstMatch(of: /<h[1-4]\b[^>]*>(.*?)<\/h[1-4]>/.dotMatchesNewlines().ignoresCase()) {
                let text = ListingTitle.clean(HTMLText.plainText(String(heading.output.1)))
                if text.count >= 15 {
                    if headings.insert(url.absoluteString).inserted { titles[url.absoluteString] = (text, match.range.lowerBound) }
                    continue
                }
            }
            let text = ListingTitle.clean(HTMLText.plainText(String(inner)))
            guard !text.isEmpty, !headings.contains(url.absoluteString),
                  text.count > (titles[url.absoluteString]?.text.count ?? 0) else { continue }
            titles[url.absoluteString] = (text, match.range.lowerBound)
        }
        return titles
    }

    private static func firstParagraph(in text: Substring) -> String? {
        guard let match = text.firstMatch(of: /<p\b[^>]*>(.*?)<\/p>/.dotMatchesNewlines()) else { return nil }
        let plain = HTMLText.plainText(String(match.output.1))
        return plain.count >= 30 ? plain : nil
    }

    /// "12-12-2026 23:08" (Romania local time) → ISO 8601, which the feed date parser accepts.
    static func stampDate(in text: Substring) -> String? {
        guard let match = text.firstMatch(of: /(\d{2})-(\d{2})-(\d{4})\s+(\d{2}):(\d{2})/) else { return nil }
        let (_, day, month, year, hour, minute) = match.output
        // Bucharest offset of that day, not today's: a summer stamp read in winter stays exact.
        return RomanianDateParser.date(from: "\(year)-\(month)-\(day)T\(hour):\(minute)")?.ISO8601Format()
    }

    /// The day embedded in the URL (…/2026/12/12/…), without a time: it must never pass for an
    /// exact publication hour.
    static func urlDate(_ url: String) -> String? {
        guard let match = url.firstMatch(of: /\/(\d{4})\/(\d{2})\/(\d{2})\//) else { return nil }
        return "\(match.output.1)-\(match.output.2)-\(match.output.3)"
    }

    private static func section(of url: String) -> String? {
        URL(string: url)?.pathComponents.dropFirst().first
    }
}
