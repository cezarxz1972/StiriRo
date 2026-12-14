import Foundation

/// Maps article slugs to the thumbnail the homepage shows next to them.
///
/// Used for outlets whose RSS has no images (HotNews) and for homepage-built feeds
/// (Agerpres). Each article link "owns" the HTML up to the next distinct article link;
/// the first real image in that span (or a CSS background image just before it) is its thumbnail.
public enum HomepageImageParser {
    public static func images(html: String, source: NewsSource) -> [String: URL] {
        let spans = ArticleSpans(html: html, source: source)
        var result: [String: URL] = [:]
        for article in spans.articles {
            for range in article.ranges {
                let lookback = min(900, html.distance(from: html.startIndex, to: range.lowerBound))
                let before = html[html.index(range.lowerBound, offsetBy: -lookback)..<range.lowerBound]
                guard let image = firstImage(in: html[range]) ?? lastBackgroundImage(in: before).flatMap({ PromoImageFilter.isPromo($0) ? nil : $0 }),
                      let url = URL(string: image.replacing("&amp;", with: "&"), relativeTo: source.homepageURL)?.absoluteURL
                else { continue }
                result[article.slug] = upscaledWordPressImage(url)
                break
            }
        }
        return result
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

    static func firstImage(in text: Substring) -> String? {
        for match in text.matches(of: /<img\b[^>]*>/) {
            let tag = match.output
            // App-store badges, logos and avatars are never thumbnails.
            if PromoImageFilter.isPromoTag(tag) { continue }
            // Prefer lazy-load attributes over 1×1 placeholder `src` values.
            for attribute in ["data-src", "data-lazy-src", "src"] {
                if let value = attributeValue(attribute, in: tag), value.hasPrefix("http") || value.hasPrefix("/"),
                   !value.hasPrefix("data:"), !isIcon(value), !PromoImageFilter.isPromo(value) {
                    return value
                }
            }
        }
        return nil
    }

    static func lastBackgroundImage(in text: Substring) -> String? {
        text.matches(of: /background-image:\s*url\(['"]?([^'")]+)['"]?\)/).last.map { String($0.output.1) }
    }

    static func attributeValue(_ name: String, in tag: Substring) -> String? {
        guard let range = tag.range(of: " \(name)=\"") else { return nil }
        let rest = tag[range.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }

    private static func isIcon(_ value: String) -> Bool {
        let lower = value.lowercased()
        return lower.contains("logo") || lower.hasSuffix(".svg") || lower.contains("favicon") || lower.contains("avatar")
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

    init(html: String, source: NewsSource) {
        var occurrences: [(url: String, slug: String, start: String.Index)] = []
        let pattern = HomepageProminenceParser.articleLinkPattern(for: source)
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
