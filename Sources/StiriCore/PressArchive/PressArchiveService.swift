import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A newspaper or agency whose public WordPress search reaches back into 2008-2017.
public struct PressArchiveOutlet: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    let host: String
    /// Its oldest story.
    let start: CalendarDay
    /// Its search ignores quotes, so they are left out of the question.
    let ignoresQuotes: Bool

    var source: NewsSource { URL(string: "https://\(host)/").flatMap(NewsSource.init(articleURL:)) ?? .external(domain: host) }

    public static let all = [
        PressArchiveOutlet(id: "mediafax", name: "Mediafax", host: "www.mediafax.ro", start: .literal(2007, 3, 15), ignoresQuotes: true),
        PressArchiveOutlet(id: "hotnews", name: "HotNews", host: "hotnews.ro", start: .literal(2000, 1, 1), ignoresQuotes: false),
        PressArchiveOutlet(id: "gandul", name: "Gândul", host: "www.gandul.ro", start: .literal(2011, 3, 1), ignoresQuotes: true),
        PressArchiveOutlet(id: "economica", name: "Economica.net", host: "www.economica.net", start: .literal(2011, 10, 14), ignoresQuotes: false),
        PressArchiveOutlet(id: "ziuaveche", name: "Ziua Veche", host: "www.ziuaveche.ro", start: .literal(2010, 1, 22), ignoresQuotes: false),
        PressArchiveOutlet(id: "prosport", name: "ProSport", host: "www.prosport.ro", start: .literal(2008, 1, 31), ignoresQuotes: true),
    ]

    /// The person's own Turso index, asked beside the six; its stories carry the outlet that wrote them.
    public static let index = PressArchiveOutlet(id: "index", name: "Indexul mare", host: "", start: PressArchiveQuery.firstDay, ignoresQuotes: false)
}

/// One story of the archive; its summary is the passage where the words were found.
public struct PressArchiveStory: Identifiable, Hashable, Sendable {
    public let article: Article
    public let outlet: PressArchiveOutlet
    public var id: String { article.id }
}

/// Asks the six outlets' own public search for 2008-2017, and the Turso index when it is connected, one
/// page of 50 at a time and only for what the person searches. Nothing is stored.
public struct PressArchiveService: Sendable {
    public typealias Fetch = @Sendable (URL) async throws -> Data

    public struct Page: Sendable {
        public var stories: [PressArchiveStory] = []
        public var hasMore = false
    }

    static let pageSize = 50, lastPage = 20
    static let timeLimit: Duration = .milliseconds(8500)

    private let timeLimit: Duration
    private let fetch: Fetch
    /// nil until the person gives the app their key.
    var index: PressArchiveIndex?

    public init() {
        let client = HTTPClient(timeout: 10)
        self.init { try await client.getData($0) }
    }

    init(timeLimit: Duration = PressArchiveService.timeLimit, fetch: @escaping Fetch) {
        self.timeLimit = timeLimit
        self.fetch = fetch
    }

    func page(_ page: Int, of outlet: PressArchiveOutlet, for query: PressArchiveQuery) async throws -> Page {
        guard !query.isEmpty, outlet.start <= query.to else { return Page() }
        if outlet == .index { return try await index?.page(page, for: query) ?? Page() }
        guard let url = Self.url(outlet, query: query, page: page) else { return Page() }
        let data: Data
        do {
            data = try await Deadline.run(timeLimit) { [fetch] in try await fetch(url) }
        } catch HTTPClient.HTTPError.status(400) where page > 1 {
            // WordPress' answer past the last page.
            return Page()
        }
        guard let posts = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { throw URLError(.cannotParseResponse) }
        return Page(stories: posts.compactMap { Self.story($0, outlet: outlet, query: query) },
                    hasMore: posts.count >= Self.pageSize && page < Self.lastPage)
    }

    static func url(_ outlet: PressArchiveOutlet, query: PressArchiveQuery, page: Int) -> URL? {
        let words = WaybackService.percentEncoded(outlet.ignoresQuotes ? query.plainText : query.text)
        return URL(string: "https://\(outlet.host)/wp-json/wp/v2/posts?search=\(words)&after=\(query.from.iso)T00:00:00&before=\(query.to.iso)T23:59:59"
            + "&per_page=\(pageSize)&page=\(page)&_embed=author"
            + "&_fields=date,date_gmt,link,title,excerpt,content,author,jetpack_featured_media_url,parsely,_links,_embedded")
    }

    private static func story(_ post: [String: Any], outlet: PressArchiveOutlet, query: PressArchiveQuery) -> PressArchiveStory? {
        func text(_ key: String) -> String { HTMLText.plainText((post[key] as? [String: Any])?["rendered"] as? String ?? "") }
        guard var link = post["link"] as? String else { return nil }
        // The system refuses plain http.
        if link.hasPrefix("http://") { link = "https://" + link.dropFirst(7) }
        let title = text("title"), body = text("content")
        let passage = body.isEmpty ? text("excerpt") : body
        guard let url = URL(string: link), !title.isEmpty, query.matches(folded: PressArchiveQuery.fold(title + " " + passage)),
              let published = date(of: post, outlet: outlet) else { return nil }
        let day = CalendarDay(containing: published)
        guard day >= query.from, day <= query.to else { return nil }
        let image = (post["jetpack_featured_media_url"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
        return PressArchiveStory(article: Article(
            id: ExternalURL.articleID(for: url), source: outlet.source, title: title, summary: query.snippet(of: passage), url: url, imageURL: image,
            publishedAt: published, category: .divers, rawCategory: nil, isNoise: false, author: WordPressPostsParser.author(of: post)
        ), outlet: outlet)
    }

    private static func date(of post: [String: Any], outlet: PressArchiveOutlet) -> Date? {
        let local = post["date"] as? String, gmt = post["date_gmt"] as? String
        // HotNews stories moved in 2024 carry the local time in `date_gmt` too.
        if let gmt, !(outlet.id == "hotnews" && gmt == local), let date = RomanianDateParser.date(from: gmt + "Z") { return date }
        return local.flatMap(RomanianDateParser.date(from:))
    }
}
