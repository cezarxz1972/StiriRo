import Foundation

/// Each outlet's full-archive search endpoint (all dates, no recency filter) and its parser.
///
/// Endpoints checked in December 2026:
/// - Digi24: `/cautare?q=…&p=N` HTML results (verified: 17k+ results for a common name, 1700+ pages).
/// - HotNews: WordPress REST `/wp-json/wp/v2/posts?search=…&page=N` JSON (verified; author in `parsely`).
/// - Observator: topic archive `/articole-despre/<termeni+cu+plus>/?p=N` (verified; results back to 2020
///   and earlier with "pe 23.06.2020 la 23:15" dates). Observator has no free-text search page.
/// - Știrile ProTV `/cautare/?q=…`, Agerpres `/search?q=…`, Kanal D WordPress `/?s=…`: these paths
///   exist (robots rules name them) but could not be fetched from the build environment, so their
///   result markup is read by the generic listing parser, with a topic-archive fallback for ProTV.
public enum ArchiveSearchProvider {
    public enum Format: Sendable, Equatable {
        case html
        case wordpressJSON
    }

    public struct Endpoint: Sendable, Equatable {
        public var url: URL
        public var format: Format
    }

    /// Endpoints to try in order for one page; the first that yields results wins.
    public static func endpoints(for source: NewsSource, query: String, page: Int) -> [Endpoint] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let page = max(1, page)
        let encoded = encode(q)
        let slug = topicSlug(q)
        var urls: [(String, Format)] = []
        switch source {
        case .digi24:
            urls = [("https://www.digi24.ro/cautare?q=\(encoded)" + (page > 1 ? "&p=\(page)" : ""), .html)]
        case .hotnews:
            urls = [("https://hotnews.ro/wp-json/wp/v2/posts?search=\(encoded)&page=\(page)&per_page=20&orderby=relevance"
                + "&_fields=date,date_gmt,link,title,excerpt,jetpack_featured_media_url,parsely,yoast_head_json", .wordpressJSON)]
        case .observator:
            urls = [("https://observatornews.ro/articole-despre/\(slug)/" + (page > 1 ? "?p=\(page)" : ""), .html)]
        case .protv:
            urls = [
                ("https://stirileprotv.ro/cautare/?q=\(encoded)" + (page > 1 ? "&page=\(page)" : ""), .html),
                ("https://stirileprotv.ro/stiri-despre/\(slug.replacing("+", with: "-"))/" + (page > 1 ? "?page=\(page)" : ""), .html),
            ]
        case .agerpres:
            urls = [("https://agerpres.ro/search?q=\(encoded)" + (page > 1 ? "&page=\(page)" : ""), .html)]
        case .kanald:
            urls = [((page > 1 ? "https://www.kanald.ro/page/\(page)/" : "https://www.kanald.ro/") + "?s=\(encoded)", .html)]
        }
        return urls.compactMap { string, format in URL(string: string).map { Endpoint(url: $0, format: format) } }
    }

    /// Parses one response into articles (dates kept exactly; no cutoff).
    public static func parse(_ data: Data, format: Format, source: NewsSource, now: Date = .now) -> [Article] {
        switch format {
        case .wordpressJSON:
            return WordPressPostsParser.articles(from: data, source: source, now: now)
        case .html:
            let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            return ArticleListingParser.articles(from: ArticleListingParser.items(html: html, source: source), source: source, now: now)
        }
    }

    static func encode(_ query: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query
    }

    /// Observator / ProTV topic slugs: folded, lowercase words joined with "+".
    static func topicSlug(_ query: String) -> String {
        RomanianText.normalize(query).split(separator: " ").joined(separator: "+")
    }
}

/// Parses WordPress `/wp/v2/posts` JSON (HotNews), including the Parse.ly / Yoast author.
public enum WordPressPostsParser {
    public static func articles(from data: Data, source: NewsSource, now: Date = .now) -> [Article] {
        guard let posts = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return posts.compactMap { post in
            guard let link = post["link"] as? String, let url = URL(string: link),
                  let rawTitle = (post["title"] as? [String: Any])?["rendered"] as? String else { return nil }
            let title = HTMLText.plainText(rawTitle)
            guard !title.isEmpty else { return nil }
            let summary = ((post["excerpt"] as? [String: Any])?["rendered"] as? String).map(HTMLText.plainText) ?? ""
            let published: Date
            if let gmt = post["date_gmt"] as? String, let date = RomanianDateParser.date(from: gmt + "Z") {
                published = date
            } else {
                published = (post["date"] as? String).flatMap(RomanianDateParser.date(from:)) ?? now
            }
            let image = (post["jetpack_featured_media_url"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
            return ArticleListingParser.article(url: url, title: title, summary: summary, imageURL: image,
                                                published: min(published, now), author: author(of: post), source: source)
        }
    }

    static func author(of post: [String: Any]) -> String? {
        var candidates: [String?] = []
        if let parsely = post["parsely"] as? [String: Any], let meta = parsely["meta"] as? [String: Any] {
            candidates.append(StructuredData.name(from: meta["author"]))
            candidates.append(StructuredData.name(from: meta["creator"]))
        }
        if let yoast = post["yoast_head_json"] as? [String: Any] {
            candidates.append(yoast["author"] as? String)
        }
        return AuthorNormalizer.best(candidates)
    }
}
