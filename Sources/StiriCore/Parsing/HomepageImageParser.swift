import Foundation

/// Maps article slugs to the thumbnail the homepage shows next to them.
///
/// Used for outlets whose RSS has no images (HotNews) and for homepage-built feeds
/// (Agerpres). Each article link "owns" the HTML up to the next distinct article link;
/// the first real image in that span (or a CSS background image just before it) is its thumbnail.
///
/// Kanal D and Observator print the picture *before* the headline link, so that span would give
/// every card its neighbour's picture. Both put the article id in the image address: there the id
/// decides, and a picture that cannot be tied to the article is left out (the article page's
/// `og:image` fills the gap later). No picture is better than another story's.
public enum HomepageImageParser {
    public static func images(html: String, source: NewsSource, allSections: Bool = false) -> [String: URL] {
        let spans = ArticleSpans(html: html, source: source, allSections: allSections)
        var result = imagesByID(html: html, spans: spans, base: source.homepageURL)
        let isKeyedByID = result.count >= 3 && result.count * 4 >= spans.articles.count
        for article in spans.articles where result[article.slug] == nil {
            for range in article.ranges {
                if isKeyedByID {
                    guard let url = describedImage(in: html[range], slug: article.slug, base: source.homepageURL) else { continue }
                    result[article.slug] = url
                    break
                }
                let lookback = min(900, html.distance(from: html.startIndex, to: range.lowerBound))
                let before = html[html.index(range.lowerBound, offsetBy: -lookback)..<range.lowerBound]
                guard let url = ThumbnailExtractor.firstImage(in: html[range], base: source.homepageURL)
                    ?? lastBackgroundImage(in: before).flatMap({ ThumbnailExtractor.resolve($0, base: source.homepageURL) })
                else { continue }
                result[article.slug] = upscaledWordPressImage(url)
                break
            }
        }
        return result
    }

    /// Images whose address contains the id at the end of the article's own slug.
    private static func imagesByID(html: String, spans: ArticleSpans, base: URL) -> [String: URL] {
        let slugs = Dictionary(spans.articles.compactMap { article in articleID(article.slug).map { ($0, article.slug) } },
                               uniquingKeysWith: { first, _ in first })
        guard !slugs.isEmpty else { return [:] }
        var result: [String: URL] = [:]
        for match in html.matches(of: /<(?:img|source)\b[^>]*>/.ignoresCase()) {
            for run in match.output.matches(of: /\d{5,}/) {
                guard let slug = slugs[String(run.output)], result[slug] == nil,
                      let url = ThumbnailExtractor.firstImage(in: match.output, base: base),
                      // In the address itself, not only in an attribute next to it.
                      url.absoluteString.contains(run.output) else { continue }
                result[slug] = url
            }
        }
        return result
    }

    private static func articleID(_ slug: String) -> String? {
        guard let last = slug.split(separator: "-").last, last.count >= 5, last.allSatisfy(\.isNumber) else { return nil }
        return String(last)
    }

    /// The first image whose `alt` text talks about the article (two words of its slug).
    private static func describedImage(in text: Substring, slug: String, base: URL) -> URL? {
        let words = Set(slug.split(separator: "-").filter { $0.count > 3 }.map(String.init))
        for match in text.matches(of: /<img\b[^>]*>/.ignoresCase()) {
            guard let alt = ThumbnailExtractor.attribute("alt", in: match.output) else { continue }
            let described = Set(RomanianText.normalize(HTMLText.plainText(alt)).split(separator: " ").map(String.init))
            if described.intersection(words).count >= 2, let url = ThumbnailExtractor.firstImage(in: match.output, base: base) { return url }
        }
        return nil
    }

    /// WordPress thumbnails (`?w=96`) are too small for cards; ask for a 1024 px rendition.
    static func upscaledWordPressImage(_ url: URL) -> URL {
        guard url.path().contains("/wp-content/uploads/"),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let width = components.queryItems?.first(where: { $0.name == "w" })?.value.flatMap(Int.init),
              width < 600
        else { return url }
        components.queryItems = [URLQueryItem(name: "w", value: "1024")]
        return components.url ?? url
    }

    static func lastBackgroundImage(in text: Substring) -> String? {
        text.matches(of: /background-image:\s*url\(['"]?([^'")]+)['"]?\)/).last.map { String($0.output.1) }
    }
}

/// Splits homepage HTML into spans owned by article links. Every occurrence of a link owns
/// the HTML up to the next link to a *different* article, so an article listed both in a
/// headline ticker and in its own card keeps the card's image, date and summary.
struct ArticleSpans {
    struct ArticleLink {
        let url: String
        let slug: String
        /// Spans of every occurrence, in document order.
        var ranges: [Range<String.Index>]
    }

    /// Articles in order of first appearance.
    let articles: [ArticleLink]

    init(html: String, source: NewsSource, allSections: Bool = false) {
        var occurrences: [(url: String, slug: String, start: String.Index)] = []
        let pattern = HomepageProminenceParser.articleLinkPattern(for: source, allSections: allSections)
        for match in pattern.map({ html.matches(of: $0) }) ?? [] {
            let path = String(match.output.1)
            guard let url = URL(string: path, relativeTo: source.homepageURL)?.absoluteURL else { continue }
            let slug = URLCanonicalizer.slug(of: url)
            guard slug.count > 12 else { continue }
            occurrences.append((url.absoluteString, slug, match.range.lowerBound))
        }
        var order: [String] = []
        var bySlug: [String: ArticleLink] = [:]
        for (index, item) in occurrences.enumerated() {
            let next = occurrences[(index + 1)...].first { $0.slug != item.slug }
            let range = item.start..<(next?.start ?? html.endIndex)
            if bySlug[item.slug] == nil {
                order.append(item.slug)
                bySlug[item.slug] = ArticleLink(url: item.url, slug: item.slug, ranges: [])
            }
            bySlug[item.slug]?.ranges.append(range)
        }
        articles = order.compactMap { bySlug[$0] }
    }
}
