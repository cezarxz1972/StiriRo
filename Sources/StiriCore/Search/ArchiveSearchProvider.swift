import Foundation

/// Each outlet's full-archive listings (all dates, no recency filter) and their parser.
///
/// Checked live and against each robots.txt in December 2026:
/// - Digi24: `/cautare?q=…&p=N`, 10 results per page, newest first, back to 2014 (1,563 pages for
///   "klaus iohannis"), diacritic-insensitive.
/// - HotNews: WordPress REST `/wp-json/wp/v2/posts?search=…&page=N`, 100 per page, exact dates and
///   authors (`parsely`), `after` / `before` back to 2015.
/// - Observator: topic archive `/articole-despre/<termeni+cu+plus>/?p=N`, 50 per page, back to 2014.
///   An unknown topic answers with the homepage, a page past the end with the last page.
/// - Știrile ProTV: `/stiri-despre/<subiect>/?page=N`, 48 per page, back to 2014; 404 when there is
///   no such topic or page. See `ProTVArchiveService` for its author pages and sitemaps.
/// - Custom WordPress sites: REST search, else the search feed `/?s=…&feed=rss2&paged=N`.
///
/// Off limits to programs in robots.txt and therefore not requested: Știrile ProTV `/cautare/`,
/// Agerpres `/search`, Kanal D `/cauta…`, Observator `/cautare/`. Those outlets are read through
/// their topics, sections and sitemaps (see `ArchivePlanner`).
public enum ArchiveSearchProvider {
    public enum Format: Sendable, Equatable {
        case html
        case wordpressJSON
        /// A WordPress search or author feed.
        case rss
    }

    public struct Endpoint: Sendable, Equatable {
        public var url: URL
        public var format: Format
        /// `.primary` for the outlet's own search route, `.fallback` for secondary routes.
        public var strategy: SourceStrategy = .primary
        /// Results must contain the query words (routes that can answer with an unrelated page,
        /// e.g. a WordPress `?s=` that serves the homepage when search is disabled).
        public var requiresMatch = false
        /// The server already keeps to the period asked for (`after` / `before`).
        public var isDateFiltered = false

        public init(url: URL, format: Format, strategy: SourceStrategy = .primary, requiresMatch: Bool = false, isDateFiltered: Bool = false) {
            self.url = url
            self.format = format
            self.strategy = strategy
            self.requiresMatch = requiresMatch
            self.isDateFiltered = isDateFiltered
        }

        /// Short label for diagnostics ("hotnews.ro/wp-json/…").
        public var label: String {
            let host = url.host()?.replacing("www.", with: "") ?? ""
            let first = url.pathComponents.dropFirst().first.map { "/\($0)" } ?? "/"
            return host + first + (format == .wordpressJSON ? " (REST)" : format == .rss ? " (RSS)" : "")
        }
    }

    /// Endpoints to try in order for one page of the outlet's search or topic; the first that
    /// answers wins. Empty for outlets without one (see `ArchivePlanner`).
    /// - Parameters:
    ///   - period: kept by the server where it can (`isDateFiltered`).
    ///   - byDate: newest first instead of by relevance, where the outlet offers both.
    public static func endpoints(for source: NewsSource, query: String, page: Int, period: ArchiveDateFilter = .allTime,
                                 byDate: Bool = false) -> [Endpoint] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let page = max(1, page)
        let encoded = encode(q)
        let slug = topicSlug(q)
        let window = WordPressSite.window(period)
        func endpoint(_ string: String, _ format: Format = .html, _ strategy: SourceStrategy = .primary, requiresMatch: Bool = false) -> Endpoint? {
            URL(string: string).map {
                Endpoint(url: $0, format: format, strategy: strategy, requiresMatch: requiresMatch, isDateFiltered: format == .wordpressJSON)
            }
        }
        switch source {
        case .digi24:
            return [endpoint("https://www.digi24.ro/cautare?q=\(encoded)" + (page > 1 ? "&p=\(page)" : ""))].compactMap { $0 }
        case .hotnews:
            return [
                endpoint("https://hotnews.ro/wp-json/wp/v2/posts?search=\(encoded)&page=\(page)&per_page=\(hotnewsPageSize)&orderby=\(byDate ? "date" : "relevance")"
                    + window + "&_fields=date,date_gmt,link,title,excerpt,jetpack_featured_media_url,parsely", .wordpressJSON),
                // WordPress HTML search (verified December 2026), when the REST API is blocked.
                endpoint((page > 1 ? "https://hotnews.ro/page/\(page)/" : "https://hotnews.ro/") + "?s=\(encoded)", .html, .fallback),
            ].compactMap { $0 }
        case .observator:
            return [endpoint("https://observatornews.ro/articole-despre/\(slug)/" + (page > 1 ? "?p=\(page)" : ""))].compactMap { $0 }
        case .protv:
            return ProTVArchiveService.topicURL(slug: slug.replacing("+", with: "-"), page: page).map { [Endpoint(url: $0, format: .html)] } ?? []
        case .agerpres, .kanald:
            return []
        default:
            // Custom sources: WordPress search when the site is WordPress; otherwise none (their
            // articles are searched in the local FTS5 index and the latest feed items).
            guard source.isWordPress else { return [] }
            let site = WordPressSite(source.homepageURL)
            return [
                site.searchURL(query: q, page: page, period: period, byDate: byDate).map { Endpoint(url: $0, format: .wordpressJSON, isDateFiltered: true) },
                site.searchFeedURL(query: q, page: page).map { Endpoint(url: $0, format: .rss, strategy: .fallback) },
            ].compactMap { $0 }
        }
    }

    /// HotNews REST page size: the WordPress maximum, so one request covers 100 posts.
    public static let hotnewsPageSize = 100

    /// Results a full page carries, for listings that do not link to their other pages; a page with
    /// fewer means the outlet has no more. Slightly below the real page size so a card the parser skips never
    /// ends paging early.
    public static func fullPageThreshold(for source: NewsSource) -> Int {
        switch source {
        case .hotnews: hotnewsPageSize
        case .observator: 40   // 50 per page (verified)
        case .digi24: 8        // 10 per page (verified)
        case .protv, .agerpres, .kanald: 8
        default: source.isWordPress ? 90 : 8
        }
    }

    /// The outlet answers live keyword search (all built-in outlets; custom sources only when
    /// they are WordPress). Others are searched locally, never reported as failing.
    public static func hasRemoteSearch(_ source: NewsSource) -> Bool {
        source.isBuiltIn || source.isWordPress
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
        case .rss:
            return CustomFeedParser.articles(from: data, source: source, now: now)
        }
    }

    // MARK: Author archives

    /// Posts mentioning the name, with their `autori` term and Parse.ly author.
    public static func hotNewsAuthorLookupURL(name: String) -> URL? {
        URL(string: "https://hotnews.ro/wp-json/wp/v2/posts?search=\(encode(name))&per_page=30&_fields=id,autori,parsely")
    }

    public static func hotNewsAuthorPostsURL(termID: Int, page: Int, period: ArchiveDateFilter = .allTime) -> URL? {
        URL(string: "https://hotnews.ro/wp-json/wp/v2/posts?autori=\(termID)&per_page=\(hotnewsPageSize)&page=\(max(1, page))"
            + WordPressSite.window(period) + "&_fields=id,date,date_gmt,link,title,excerpt,jetpack_featured_media_url,parsely")
    }

    /// The `autori` term of the first post whose Parse.ly author is `name` (diacritics, case and
    /// middle initials ignored).
    public static func hotNewsAuthorTerm(in data: Data, name: String) -> Int? {
        guard let posts = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        for post in posts {
            guard let author = WordPressPostsParser.author(of: post), AuthorQueryResolver.matches(author, query: name) else { continue }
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
