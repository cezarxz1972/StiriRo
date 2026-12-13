import Foundation
import SwiftSoup

/// Multi-layer byline extraction from an article page:
/// 1. JSON-LD `NewsArticle` / `Article` → `author.name` (string, object or array)
/// 2. `<meta name="author">`, `<meta property="article:author">` (names only, not profile URLs)
/// 3. Source-specific HTML byline selectors, then generic ones (`[rel=author]`, `.author`).
///
/// A named journalist always wins over a desk byline ("Redacția Digi24"), which is kept only
/// as the fallback. (RSS `dc:creator` is layer 0 and handled by the feed parser.)
public enum AuthorExtractor {
    /// Fast path for enrichment: regex over the raw HTML for JSON-LD and meta tags; the DOM is
    /// parsed only when neither names a journalist.
    public static func author(html: String, url: URL) -> String? {
        let jsonLD = jsonLDAuthors(html: html)
        let metas = metaAuthors(html: html)
        if let named = AuthorNormalizer.best(jsonLD + metas), !AuthorNormalizer.isDesk(named) { return named }
        let selectors = (try? SwiftSoup.parse(html, url.absoluteString)).map { selectorAuthors(document: $0, url: url) } ?? []
        return AuthorNormalizer.best(jsonLD + metas + selectors)
    }

    /// Same layers on an already parsed document (used by `ArticleExtractor`).
    static func author(document: Document, url: URL, structuredAuthor: String?) -> String? {
        let metas = ["author", "article:author", "dc.creator", "parsely-author", "sailthru.author"].compactMap { name in
            (try? document.select("meta[name=\(name)], meta[property=\(name)]").first()?.attr("content")).flatMap(nonURL)
        }
        return AuthorNormalizer.best([structuredAuthor] + metas + selectorAuthors(document: document, url: url))
    }

    static func selectorAuthors(document: Document, url: URL) -> [String?] {
        let rules = ExtractionRules.rules(for: NewsSource(articleURL: url))
        let generic = ["[rel=author]", "[itemprop=author] [itemprop=name]", "[itemprop=author]", ".byline", ".author-name", ".author", "[class*=autor] a", "a[href*=/autor/]", "a[href*=/author/]"]
        return (rules.author + generic).map { selector in try? document.select(selector).first()?.text() }
    }

    static func jsonLDAuthors(html: String) -> [String?] {
        var names: [String?] = []
        for match in html.matches(of: /<script[^>]*application\/ld\+json[^>]*>(.*?)<\/script>/.dotMatchesNewlines().ignoresCase()) {
            guard let data = String(match.output.1).data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
                  let article = StructuredData.findArticle(in: json) else { continue }
            names.append(StructuredData.name(from: article["author"]))
        }
        return names
    }

    static func metaAuthors(html: String) -> [String?] {
        var names: [String?] = []
        for match in html.matches(of: /<meta\b[^>]*>/.ignoresCase()) {
            let tag = match.output
            let lower = tag.lowercased()
            guard lower.contains("\"author\"") || lower.contains("\"article:author\"") || lower.contains("\"parsely-author\"")
                    || lower.contains("\"dc.creator\"") else { continue }
            if let content = tag.firstMatch(of: /content\s*=\s*"([^"]*)"/.ignoresCase()) {
                names.append(nonURL(String(content.output.1)))
            }
        }
        return names
    }

    private static func nonURL(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        return trimmed.lowercased().hasPrefix("http") ? nil : trimmed
    }
}
