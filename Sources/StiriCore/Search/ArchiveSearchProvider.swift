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
///
/// Re-audited 13 Dec 2026 (for multi-page harvesting):
/// - Digi24: 10 results per page, `&p=N` up to the last page (171 pages for "sedinta de guvern");
///   diacritic-insensitive (`sedinta` and `ședința` both report 1,707 results, same order).
/// - HotNews REST accepts `per_page=100` (the WordPress maximum); `sedinta` and `ședința` return
///   the same posts, so its search is diacritic-insensitive.
/// - Observator: 50 results per topic page, `?p=N`; the slug is folded so diacritics never matter.
/// - ProTV `/cautare/` and Agerpres `/search` are robots-disallowed for the audit fetcher; Kanal D
///   `/?s=` still answers with the homepage. Their diacritic handling is unknown, so a sparse
///   answer to a query with diacritics is retried without them (see `ArchiveSearchService`).
public enum ArchiveSearchProvider {
    public enum Format: Sendable, Equatable {
        case html
        case wordpressJSON
    }

    public struct Endpoint: Sendable, Equatable {
        public var url: URL
        public var format: Format
        /// `.primary` for the outlet's own search route, `.fallback` for secondary routes.
        public var strategy: SourceStrategy = .primary
        /// Results must contain the query words (routes that can answer with an unrelated page,
        /// e.g. a WordPress `?s=` that serves the homepage when search is disabled).
        public var requiresMatch = false

        public init(url: URL, format: Format, strategy: SourceStrategy = .primary, requiresMatch: Bool = false) {
            self.url = url
            self.format = format
            self.strategy = strategy
            self.requiresMatch = requiresMatch
        }

        /// Short label for diagnostics ("hotnews.ro/wp-json/…").
        public var label: String {
            let host = url.host()?.replacing("www.", with: "") ?? ""
            let first = url.pathComponents.dropFirst().first.map { "/\($0)" } ?? "/"
            return host + first + (format == .wordpressJSON ? " (REST)" : "")
        }
    }

    /// Endpoints to try in order for one page; the first that yields results wins.
    public static func endpoints(for source: NewsSource, query: String, page: Int) -> [Endpoint] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let page = max(1, page)
        let encoded = encode(q)
        let slug = topicSlug(q)
        var urls: [(String, Format, SourceStrategy, Bool)] = []
        switch source {
        case .digi24:
            urls = [("https://www.digi24.ro/cautare?q=\(encoded)" + (page > 1 ? "&p=\(page)" : ""), .html, .primary, false)]
        case .hotnews:
            urls = [
                ("https://hotnews.ro/wp-json/wp/v2/posts?search=\(encoded)&page=\(page)&per_page=\(hotnewsPageSize)&orderby=relevance"
                    + "&_fields=date,date_gmt,link,title,excerpt,jetpack_featured_media_url,parsely", .wordpressJSON, .primary, false),
                // WordPress HTML search (verified December 2026), when the REST API is blocked.
                ((page > 1 ? "https://hotnews.ro/page/\(page)/" : "https://hotnews.ro/") + "?s=\(encoded)", .html, .fallback, false),
            ]
        case .observator:
            urls = [("https://observatornews.ro/articole-despre/\(slug)/" + (page > 1 ? "?p=\(page)" : ""), .html, .primary, false)]
        case .protv:
            urls = [
                ("https://stirileprotv.ro/cautare/?q=\(encoded)" + (page > 1 ? "&page=\(page)" : ""), .html, .primary, false),
                ("https://stirileprotv.ro/stiri-despre/\(slug.replacing("+", with: "-"))/" + (page > 1 ? "?page=\(page)" : ""), .html, .fallback, false),
            ]
        case .agerpres:
            urls = [("https://agerpres.ro/search?q=\(encoded)" + (page > 1 ? "&page=\(page)" : ""), .html, .primary, false)]
        case .kanald:
            urls = [
                ((page > 1 ? "https://www.kanald.ro/page/\(page)/" : "https://www.kanald.ro/") + "?s=\(encoded)", .html, .primary, true),
                ("https://www.kanald.ro/cautare?q=\(encoded)" + (page > 1 ? "&page=\(page)" : ""), .html, .fallback, true),
            ]
        default:
            // Custom sources: WordPress REST search when the site is WordPress; otherwise none
            // (their articles are searched in the local FTS5 index and the latest feed items).
            guard source.isWordPress else { return [] }
            let site = WordPressSite(source.homepageURL)
            if let rest = site.searchURL(query: q, page: page) { urls.append((rest.absoluteString, .wordpressJSON, .primary, false)) }
            let home = site.base.absoluteString
            urls.append(((page > 1 ? "\(home)/page/\(page)/" : "\(home)/") + "?s=\(encoded)", .html, .fallback, true))
        }
        return urls.compactMap { string, format, strategy, requiresMatch in
            URL(string: string).map { Endpoint(url: $0, format: format, strategy: strategy, requiresMatch: requiresMatch) }
        }
    }

    /// HotNews REST page size: the WordPress maximum, so one request covers 100 posts.
    public static let hotnewsPageSize = 100

    /// Results a full page carries; a page with fewer means the outlet has no more.
    /// Slightly below the real page size so a card the parser skips never ends paging early.
    public static func fullPageThreshold(for source: NewsSource) -> Int {
        switch source {
        case .hotnews: hotnewsPageSize
        case .observator: 40   // 50 per page (verified)
        case .digi24: 8        // 10 per page (verified)
        case .protv, .agerpres, .kanald: 8
        default: source.isWordPress ? 90 : 8
        }
    }

    /// Outlets whose server search may treat "ședința" and "sedinta" differently (not verified
    /// insensitive), so a sparse answer is retried with the diacritic-free query.
    public static func mayBeDiacriticSensitive(_ source: NewsSource) -> Bool {
        switch source {
        case .digi24, .hotnews, .observator: false
        case .protv, .agerpres, .kanald: true
        // WordPress search runs on MySQL's accent-insensitive collation.
        default: !source.isWordPress
        }
    }

    /// The outlet answers live keyword search (all built-in outlets; custom sources only when
    /// they are WordPress). Others are searched locally, never reported as failing.
    public static func hasRemoteSearch(_ source: NewsSource) -> Bool {
        source.isBuiltIn || source.isWordPress
    }

    /// The query without diacritics, keeping its words ("Ședința Guvernului" → "sedinta guvernului"),
    /// or nil when it has none to remove.
    public static func asciiVariant(of query: String) -> String? {
        let folded = RomanianText.normalize(query).split(separator: " ").joined(separator: " ")
        let plain = query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
        return folded != plain && !folded.isEmpty ? folded : nil
    }

    /// Parses one response into articles (dates kept exactly; no cutoff).
    public static func parse(_ data: Data, format: Format, source: NewsSource, now: Date = .now) -> [Article] {
        switch format {
        case .wordpressJSON:
            return WordPressPostsParser.articles(from: data, source: source, now: now)
        case .html:
            let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            // Results only: sidebar / footer widgets of the results page are never read.
            return ArticleListingParser.articles(from: ArticleListingParser.items(html: html, source: source, mainRegionOnly: true),
                                                 source: source, now: now)
        }
    }

    // MARK: Author archives

    public static func hasAuthorArchive(_ source: NewsSource) -> Bool {
        [.hotnews, .digi24, .protv].contains(source) || (source.isCustom && source.isWordPress)
    }

    /// "Adriana Stere" → "adriana-stere" (the outlets' author slugs carry no diacritics).
    public static func authorSlug(_ name: String) -> String {
        RomanianText.normalize(name).split(separator: " ").joined(separator: "-")
    }

    public static func authorArchiveURL(source: NewsSource, name: String, page: Int) -> URL? {
        let slug = authorSlug(name)
        guard slug.contains("-") else { return nil } // a full name, not one word
        switch source {
        case .digi24: return URL(string: "https://www.digi24.ro/autor/\(slug)" + (page > 1 ? "?p=\(page)" : ""))
        case .protv: return URL(string: "https://stirileprotv.ro/autor/\(slug)/" + (page > 1 ? "?page=\(page)" : ""))
        default: return nil
        }
    }

    /// Posts mentioning the name, with their `autori` term and Parse.ly author.
    public static func hotNewsAuthorLookupURL(name: String) -> URL? {
        URL(string: "https://hotnews.ro/wp-json/wp/v2/posts?search=\(encode(name))&per_page=30&_fields=id,autori,parsely")
    }

    public static func hotNewsAuthorPostsURL(termID: Int, page: Int) -> URL? {
        URL(string: "https://hotnews.ro/wp-json/wp/v2/posts?autori=\(termID)&per_page=\(hotnewsPageSize)&page=\(max(1, page))"
            + "&_fields=id,date,date_gmt,link,title,excerpt,jetpack_featured_media_url,parsely")
    }

    /// The `autori` term of the first post whose Parse.ly author is `name` (diacritics, case and
    /// middle initials ignored).
    public static func hotNewsAuthorTerm(in data: Data, name: String) -> Int? {
        guard let posts = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        for post in posts {
            guard let author = WordPressPostsParser.author(of: post), AuthorFilter.matches(author, name: name) else { continue }
            if let terms = post["autori"] as? [Int], terms.count == 1 { return terms[0] }
            if let terms = post["autori"] as? [Any], let first = terms.first as? Int, terms.count == 1 { return first }
        }
        return nil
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
            var precision = DatePrecision.second
            let local = post["date"] as? String
            let gmt = post["date_gmt"] as? String
            // Posts HotNews migrated in 2024 carry the local time in `date_gmt` too; read as UTC
            // they would show two or three hours late.
            if let gmt, !(source == .hotnews && gmt == local), let date = RomanianDateParser.date(from: gmt + "Z") {
                published = date
            } else if let date = local.flatMap(RomanianDateParser.date(from:)) {
                published = date
            } else {
                published = now
                precision = .unknown
            }
            let image = (post["jetpack_featured_media_url"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
                ?? embeddedImage(of: post)
            return ArticleListingParser.article(url: url, title: title, summary: summary, imageURL: image,
                                                published: min(published, now), author: author(of: post), source: source,
                                                precision: precision)
                .withOutletUpdate(modified(post).map { min($0, now) })
        }
    }

    private static func modified(_ post: [String: Any]) -> Date? {
        (post["modified_gmt"] as? String).flatMap { RomanianDateParser.date(from: $0 + "Z") }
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
        // `_embed=author` (custom WordPress sources): the post author's public display name.
        if let embedded = post["_embedded"] as? [String: Any], let authors = embedded["author"] as? [[String: Any]] {
            candidates += authors.map { $0["name"] as? String }
        }
        return AuthorNormalizer.best(candidates)
    }

    /// `_embed=wp:featuredmedia`: the featured image (a medium size when offered).
    static func embeddedImage(of post: [String: Any]) -> URL? {
        guard let embedded = post["_embedded"] as? [String: Any],
              let media = (embedded["wp:featuredmedia"] as? [[String: Any]])?.first else { return nil }
        if let sizes = (media["media_details"] as? [String: Any])?["sizes"] as? [String: Any] {
            for key in ["medium_large", "large", "medium"] {
                if let url = (sizes[key] as? [String: Any])?["source_url"] as? String, let parsed = URL(string: url) { return parsed }
            }
        }
        return (media["source_url"] as? String).flatMap(URL.init(string:))
    }
}
