import Foundation
import SwiftSoup

/// Last-resort listing parser for when an outlet changes its HTML classes and the
/// source-specific parsers find nothing. It relies only on markup every news site keeps for
/// search engines: JSON-LD `ItemList` / `NewsArticle` entries, `<article>` cards, and finally
/// same-site links whose path looks like an article (long hyphenated slug, numeric id or
/// `.html`) with headline-length anchor text.
public enum GenericListingParser {
    public static func articles(html: String, source: NewsSource, now: Date = .now) -> [Article] {
        guard let document = try? SwiftSoup.parse(html, source.homepageURL.absoluteString) else { return [] }
        var collector = Collector(source: source)
        jsonLD(document, into: &collector)
        articleCards(document, into: &collector)
        if collector.items.count < 5 { articleLinks(document, into: &collector) }
        return collector.items.map { item in
            let urlDay = HomepageFeedParser.urlDate(item.url.absoluteString).flatMap(RomanianDateParser.date(from:))
            let precision: DatePrecision = item.published != nil ? .second : (urlDay != nil ? .day : .unknown)
            return ArticleListingParser.article(
                url: item.url, title: item.title, summary: item.summary, imageURL: item.image,
                published: min(item.published ?? urlDay ?? now, now),
                author: nil, source: source, precision: precision
            )
        }
    }

    struct Item {
        var url: URL
        var title: String
        var summary = ""
        var image: URL?
        var published: Date?
    }

    struct Collector {
        let source: NewsSource
        var items: [Item] = []
        var seen = Set<String>()

        mutating func add(_ item: Item) {
            guard GenericListingParser.isArticleURL(item.url, source: source) else { return }
            let title = ListingTitle.clean(item.title)
            guard title.count >= 15, title.count <= 300 else { return }
            guard seen.insert(URLCanonicalizer.canonical(item.url)).inserted else { return }
            var copy = item
            copy.title = title
            items.append(copy)
        }
    }

    // MARK: - Strategies

    /// `ItemList.itemListElement[]` and standalone `NewsArticle` / `Article` objects.
    static func jsonLD(_ document: Document, into collector: inout Collector) {
        guard let scripts = try? document.select("script[type=application/ld+json]") else { return }
        for script in scripts {
            guard let data = script.data().data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) else { continue }
            visit(json, into: &collector, depth: 0)
        }
    }

    private static func visit(_ node: Any, into collector: inout Collector, depth: Int) {
        guard depth < 6 else { return }
        if let array = node as? [Any] {
            for element in array { visit(element, into: &collector, depth: depth + 1) }
            return
        }
        guard let object = node as? [String: Any] else { return }
        if let graph = object["@graph"] { visit(graph, into: &collector, depth: depth + 1) }
        if let list = object["itemListElement"] { visit(list, into: &collector, depth: depth + 1) }
        if let item = object["item"] { visit(item, into: &collector, depth: depth + 1) }
        let type = (object["@type"] as? String) ?? ((object["@type"] as? [String])?.first ?? "")
        let isArticle = ["NewsArticle", "Article", "ReportageNewsArticle", "BlogPosting", "ListItem", "VideoObject"].contains(type)
        guard isArticle,
              let link = (object["url"] as? String) ?? (object["@id"] as? String) ?? (object["mainEntityOfPage"] as? String),
              let url = URL(string: link) else { return }
        let title = (object["headline"] as? String) ?? (object["name"] as? String) ?? ""
        let image: URL? = {
            if let string = object["image"] as? String { return URL(string: string) }
            if let dict = object["image"] as? [String: Any], let string = dict["url"] as? String { return URL(string: string) }
            if let array = object["image"] as? [Any], let string = array.first as? String { return URL(string: string) }
            return nil
        }()
        let published = (object["datePublished"] as? String).flatMap(RomanianDateParser.date(from:))
        let summary = (object["description"] as? String).map(HTMLText.plainText) ?? ""
        collector.add(Item(url: url, title: HTMLText.plainText(title), summary: summary, image: image, published: published))
    }

    /// `<article>` cards: the headline link, a `<time datetime>`, the first image and teaser.
    static func articleCards(_ document: Document, into collector: inout Collector) {
        guard let cards = try? document.select("article") else { return }
        for card in cards {
            let anchor = (try? card.select("h1 a[href], h2 a[href], h3 a[href], h4 a[href]").first())
                ?? (try? card.select("a[href]").first())
            guard let anchor, let href = try? anchor.absUrl("href"), let url = URL(string: href) else { continue }
            let headline = (try? card.select("h1, h2, h3, h4").first()?.text()) ?? ""
            let title = headline.count >= 15 ? headline : ((try? anchor.text()) ?? "")
            let published = (try? card.select("time[datetime]").first()?.attr("datetime")).flatMap(RomanianDateParser.date(from:))
            // A card inside this one keeps its picture.
            let own = (try? card.select("img"))?.array().first { img in img.parents().array().first { $0.tagName() == "article" } === card }
            let image = own.flatMap { img -> URL? in
                for attribute in ["data-src", "data-lazy-src", "src"] {
                    if let value = try? img.absUrl(attribute), !value.isEmpty, let url = URL(string: value),
                       ReaderImageFilter.isEditorial(url) { return url }
                }
                return nil
            }
            let teaser = (try? card.select("p").first()?.text()).map(HTMLText.collapseWhitespace) ?? ""
            collector.add(Item(url: url, title: title, summary: teaser.count >= 30 ? teaser : "", image: image, published: published))
        }
    }

    /// Same-site links with an article-like path and headline-length text.
    static func articleLinks(_ document: Document, into collector: inout Collector) {
        guard let anchors = try? document.select("a[href]") else { return }
        for anchor in anchors {
            guard let href = try? anchor.absUrl("href"), let url = URL(string: href),
                  let text = try? anchor.text(), text.count >= 25 else { continue }
            collector.add(Item(url: url, title: text))
        }
    }

    /// Same outlet host and an article-shaped path (not a section, tag, author or search page).
    public static func isArticleURL(_ url: URL, source: NewsSource) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              NewsSource(articleURL: url) == source else { return false }
        let path = url.path().lowercased()
        let excluded = ["/tag/", "/tags/", "/autor/", "/author/", "/cautare", "/search", "/categorie/", "/category/",
                        "/page/", "/login", "/contact", "/despre", "/abonare", "/newsletter", "/emisiuni/", "/live"]
        if excluded.contains(where: path.contains) { return false }
        guard let last = url.pathComponents.last(where: { $0 != "/" }) else { return false }
        if last.hasSuffix(".html") || last.hasSuffix(".htm") { return last.count >= 15 }
        let hyphens = last.count { $0 == "-" }
        let endsWithID = last.range(of: #"-\d{4,}$"#, options: .regularExpression) != nil
        return hyphens >= 3 || endsWithID
    }
}
