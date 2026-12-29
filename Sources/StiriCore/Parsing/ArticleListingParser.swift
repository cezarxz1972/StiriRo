import Foundation

/// One article found on a listing page (search results, tag archive, "ultimele știri").
public struct ListingItem: Hashable, Sendable {
    public var url: URL
    public var title: String
    public var summary: String
    public var imageURL: URL?
    public var author: String?
    /// nil when the listing printed no date for the item.
    public var published: RomanianDateParser.Result?
    /// Whether the card says the story has a video; nil when the outlet's cards do not tell.
    public var hasVideo: Bool?
}

/// Parses an outlet's HTML listing page into items using the outlet's verified article-URL
/// pattern (the same one the homepage parsers use), so navigation links, ads and promos are
/// ignored. Each article "owns" the HTML up to the next article link; its date, byline, image
/// and teaser are read from that span.
///
/// Search, author and topic pages are read with `mainRegionOnly`: sidebars ("Ultimele știri",
/// "Cele mai citite"), menus and the footer are cut first (`ListingRegion`), so site-wide widgets
/// never leak into results and the last result's span never runs into the footer's store badges.
public enum ArticleListingParser {
    public static func items(html fullHTML: String, source: NewsSource, mainRegionOnly: Bool = false) -> [ListingItem] {
        // Every list of Știrile ProTV is made of the same cards; its homepage is not.
        if source == .protv {
            let cards = ProTVCards.items(html: fullHTML)
            if !cards.isEmpty { return cards }
        }
        let html = mainRegionOnly ? ListingRegion.mainContent(fullHTML) : fullHTML
        let spans = ArticleSpans(html: html, source: source, allSections: mainRegionOnly)
        let titles = HomepageFeedParser.anchorTitles(html: html, source: source)
        let images = HomepageImageParser.images(html: html, source: source, allSections: mainRegionOnly)
        // Știrile ProTV marks every card of an archive page whose story has its own video. A page
        // without a single mark proves nothing: the design may have changed.
        let marksVideos = source == .protv && mainRegionOnly && html.contains(ListingRegion.videoIcon)
        var result: [ListingItem] = []
        var seen = Set<String>()
        for article in spans.articles {
            guard let url = URL(string: article.url), !(source == .protv && ProTVArchiveService.isForeign(url)),
                  let title = titles[article.url]?.text, title.count >= 15,
                  seen.insert(URLCanonicalizer.canonical(url)).inserted else { continue }
            // Look a little before the link too: many cards print the date above the headline.
            let texts: [Substring] = article.ranges.prefix(2).map { range in
                let lookback = min(400, html.distance(from: html.startIndex, to: range.lowerBound))
                let start = html.index(range.lowerBound, offsetBy: -lookback)
                let own = CardBoundary.ownText(html[range])
                let end = html.index(range.lowerBound, offsetBy: min(2500, own.count))
                return html[CardBoundary.start(before: range.lowerBound, in: html[start..<range.lowerBound])..<end]
            }
            let ownTexts = article.ranges.prefix(2).map { html[$0] }
            let ownDates = ownTexts.map(CardBoundary.ownText)
            let printed = { (text: Substring) in date(in: text, title: title) }
            let day = HomepageFeedParser.urlDate(article.url)
            result.append(ListingItem(
                url: url,
                title: title,
                summary: ownTexts.lazy.compactMap(teaser).first ?? "",
                imageURL: images[article.slug],
                author: ownTexts.lazy.compactMap(byline).first,
                published: ownDates.lazy.compactMap(printed).first ?? texts.lazy.compactMap(printed).first
                    ?? article.ranges.lazy.compactMap { range in day.flatMap { clock(before: range.lowerBound, in: html, day: $0) } }.first
                    ?? day.flatMap(RomanianDateParser.parse),
                hasVideo: marksVideos ? ownTexts.contains { $0.contains(ListingRegion.videoIcon) } : nil
            ))
        }
        return result
    }

    /// `<time datetime>` first (exact, often with seconds), then printed dates.
    ///
    /// A printed date counts only in a short label of its own. "Cu cât cresc pensiile de la
    /// 1 ianuarie 2027" names a date in the headline or teaser; it is not when the story appeared.
    static func date(in text: Substring, title: String = "", now: Date = .now) -> RomanianDateParser.Result? {
        guard let result = printedDate(in: text, title: title),
              CalendarDay(containing: result.date) <= CalendarDay(containing: now) else { return nil }
        return result
    }

    /// "15:15 - <a href=…/2026/12/24/…>" (Agerpres lists): the hour printed right before the link,
    /// on the day its URL names.
    static func clock(before link: String.Index, in html: String, day: String) -> RomanianDateParser.Result? {
        let start = html.index(link, offsetBy: -40, limitedBy: html.startIndex) ?? html.startIndex
        guard let match = html[start..<link].firstMatch(of: />\s*(\d{2}:\d{2})\s*-\s*<a\s+$/) else { return nil }
        return RomanianDateParser.parse("\(day)T\(match.output.1)")
    }

    /// The short texts between tags, without headings and the headline itself.
    private static func labels(in text: Substring, title: String) -> String {
        String(text.prefix(6000)).replacing(/<h[1-6]\b.*?<\/h[1-6]>/.dotMatchesNewlines().ignoresCase(), with: " ")
            .replacing(/<[^>]*>/, with: "\u{1}")
            .split(separator: "\u{1}")
            .map { HTMLText.plainText(String($0)) }
            .filter { !$0.isEmpty && $0.count <= 60 && $0 != title }
            .joined(separator: " ")
    }

    private static func printedDate(in text: Substring, title: String) -> RomanianDateParser.Result? {
        if let match = text.firstMatch(of: /<time\b[^>]*datetime="([^"]+)"/.ignoresCase()),
           let parsed = RomanianDateParser.parse(String(match.output.1)) {
            return parsed
        }
        for match in text.matches(of: /data-(?:date|time|published)="([^"]+)"/.ignoresCase()) {
            if let parsed = RomanianDateParser.parse(String(match.output.1)) { return parsed }
        }
        let visible = labels(in: text, title: title)
        if let match = visible.firstMatch(of: /\d{1,2}[.\-\/]\d{1,2}[.\-\/]\d{4}(?:[^\d]{1,12}?\d{1,2}:\d{2}(?::\d{2})?)?/) {
            return RomanianDateParser.parse(String(match.output))
        }
        let months = "ianuarie|februarie|martie|aprilie|mai|iunie|iulie|august|septembrie|octombrie|noiembrie|decembrie"
        if let regex = try? Regex("\\d{1,2}\\s+(?:\(months))\\s+\\d{4}(?:[^\\d]{1,8}\\d{1,2}:\\d{2})?").ignoresCase(),
           let match = visible.firstMatch(of: regex) {
            return RomanianDateParser.parse(String(visible[match.range]))
        }
        return nil
    }

    static func byline(in text: Substring) -> String? {
        let pattern = /<(?:span|div|p|a)\b[^>]*class="[^"]*(?:author|autor|byline)[^"]*"[^>]*>(.*?)<\/(?:span|div|p|a)>/
        guard let match = text.firstMatch(of: pattern.dotMatchesNewlines().ignoresCase()) else { return nil }
        return AuthorNormalizer.normalize(String(match.output.1))
    }

    private static func teaser(in text: Substring) -> String? {
        guard let match = text.firstMatch(of: /<p\b[^>]*>(.*?)<\/p>/.dotMatchesNewlines()) else { return nil }
        let plain = HTMLText.plainText(String(match.output.1))
        return plain.count >= 30 ? plain : nil
    }

    /// Converts listing items to `Article`s (category, noise and identity as for feeds).
    /// A card that printed no date gets `.unknown` precision: `publishedAt` is then only the time
    /// it was found (a sort key), never presented as its publication time.
    public static func articles(from items: [ListingItem], source: NewsSource, now: Date = .now) -> [Article] {
        items.map { item in
            var article = article(url: item.url, title: item.title, summary: item.summary, imageURL: item.imageURL,
                                  published: min(item.published?.date ?? now, now), author: item.author, source: source,
                                  precision: item.published.map { DatePrecision($0.precision) } ?? .unknown)
            article.hasVideo = item.hasVideo
            return article
        }
    }

    static func article(url: URL, title: String?, summary: String, imageURL: URL?, published: Date, author: String?,
                        source: NewsSource, precision: DatePrecision = .second) -> Article {
        let headline = title ?? SitemapParser.title(fromSlug: url)
        return Article(
            id: URLCanonicalizer.canonical(url),
            source: source,
            title: headline,
            summary: summary,
            url: url,
            imageURL: imageURL,
            publishedAt: published,
            category: CategoryClassifier.classify(source: source, rawCategory: nil, url: url, title: headline, summary: summary),
            rawCategory: nil,
            isNoise: NoiseFilter.isNoise(title: headline, rawCategory: nil, url: url),
            author: author,
            datePrecision: precision,
            isSlugStub: title == nil ? true : nil
        )
    }
}
