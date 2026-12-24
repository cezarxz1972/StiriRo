import Foundation

/// One way through an outlet's archive for one search: an author page, a topic, a search, its
/// sitemaps. An outlet usually has several, tried in order (see `ArchivePlan`).
struct ArchiveRoute: Sendable {
    enum Kind: Sendable {
        case listing(Listing)
        /// Sitemap files read a few at a time; "page" N is the N-th group.
        case sitemaps([SitemapVolume], perPage: Int)
        /// Observator's numbered files; what each covers is read from the files themselves.
        case observatorSitemaps
    }

    struct Listing: Sendable {
        /// Alternative addresses of one page, best first. The one that answers for the first page
        /// is kept for the following ones.
        var endpoints: @Sendable (Int) -> [ArchiveSearchProvider.Endpoint]
        /// How the page links to its other pages, nil when it does not.
        var pager: (parameter: ListingPager.Parameter, path: String)?
        /// Stories on a full page, for listings that link to no other page.
        var fullPage: Int
        /// Pages per day, for a first guess on listings that do not say how long they are.
        var pagesPerDay: Double?
        /// Agerpres section, read by its own parser.
        var agerpresSection: String?
        /// The page is only right when its heading names the journalist (sites that answer an
        /// unknown address with some other page).
        var checksHeading = false
        /// The outlet's search: its first page always exists, so "404" there is a fault. A topic or
        /// an author the outlet does not have simply answers "404".
        var isSearch = false
        /// What was searched, for reading a page whose layout is no longer recognised.
        var subject = ""
    }

    var label: String
    var kind: Kind
    /// The listing is this journalist's own page: its stories carry their name.
    var author: String?
    /// Words a story's headline must have (listings of everything: sections, sitemaps).
    var words: [String] = []
    /// Only read during "Cercetare profundă", or when nothing before it found anything.
    var isDeep = false
    /// Routes that are different spellings of the same address: once one finds stories, the
    /// others are skipped.
    var group: Int?
    /// Pause between two pages (Kanal D's robots.txt asks for 10 seconds between requests).
    var pause: Duration?
}

/// Every route of one outlet for one search.
struct ArchivePlan: Sendable {
    var routes: [ArchiveRoute] = []
    /// The routes are parallel lists (Agerpres sections): one page of each in turn.
    var isInterleaved = false
}

/// Where a search stands in an outlet's archive: which page of which route comes next. Handing it
/// back continues exactly there ("Încarcă articole mai vechi").
public struct ArchiveCursor: Hashable, Sendable {
    public struct Position: Hashable, Sendable {
        public var page = 1
        public var isDone = false
        /// Stories this route gave so far.
        public var found = 0
        /// The page where the period starts was already looked up.
        public var isSeeked = false
        /// Which of the route's alternative addresses answers.
        public var endpoint: Int?

        public init() {}
    }

    public internal(set) var positions: [Position] = []

    public init() {}

    /// Starts at a given page of the first route.
    public init(page: Int) {
        var first = Position()
        first.page = max(1, page)
        positions = [first]
    }

    /// The route to read next, nil when there is none (at this depth).
    func next(in plan: ArchivePlan, deep: Bool) -> Int? {
        let open = plan.routes.indices.filter { index in
            guard !positions[index].isDone else { return false }
            guard let group = plan.routes[index].group else { return true }
            return !plan.routes.indices.contains { $0 != index && plan.routes[$0].group == group && positions[$0].found > 0 }
        }
        let quick = open.filter { !plan.routes[$0].isDeep }
        let foundQuickly = plan.routes.indices.contains { !plan.routes[$0].isDeep && positions[$0].found > 0 }
        let candidates = !quick.isEmpty ? quick : deep || !foundQuickly ? open : []
        return plan.isInterleaved ? candidates.min { (positions[$0].page, $0) < (positions[$1].page, $1) } : candidates.first
    }
}

/// One step of an outlet's archive.
public struct ArchiveStep: Sendable {
    /// New stories, nil when the outlet could not be read (`failure` says why).
    public var articles: [Article]?
    public var cursor: ArchiveCursor
    public var state: SourceHarvestState
    /// What is being read ("pagina 4", "arhiva 2021–2022"), for the progress line.
    public var note: String?
    /// false when nothing was left to read at this depth.
    public var didRead = true
}

/// Which routes each outlet offers (addresses checked live and against robots.txt, Dec 2026).
enum ArchivePlanner {
    /// What had to be looked up online before the plan could be written.
    struct Lookups: Sendable {
        var hotNewsAuthor: Int?
        var wordPressAuthor: Int?
        /// `https://observatornews.ro/autori/<nume>-id<N>.html`
        var observatorAuthorPage: URL?
        /// Author slugs of the outlet's own list that fit the name.
        var knownSlugs: [String] = []
    }

    static func plan(source: NewsSource, query: SearchQuery, lookups: Lookups = Lookups(), now: Date = .now) -> ArchivePlan {
        let text = query.trimmed, period = query.period
        let words = SearchMatcher.terms(text)
        guard !words.isEmpty else { return ArchivePlan() }
        let isAuthor = query.mode == .author
        var plan = ArchivePlan()

        if isAuthor { plan.routes += authorPages(source: source, name: text, period: period, lookups: lookups) }

        switch source {
        case .digi24:
            // `/cautare` is open to programs (robots.txt), 10 a page, newest first, back to 2014.
            plan.routes.append(search(source, query: query, pager: (.p, "cautare"), fullPage: 8, isDeep: isAuthor))
        case .hotnews:
            plan.routes.append(search(source, query: query, pager: nil, fullPage: ArchiveSearchProvider.hotnewsPageSize, isDeep: isAuthor))
        case .protv:
            let slug = words.joined(separator: "-")
            plan.routes.append(ArchiveRoute(label: "subiect", kind: .listing(.init(
                endpoints: { page in ProTVArchiveService.topicURL(slug: slug, page: page).map { [.init(url: $0, format: .html)] } ?? [] },
                pager: (.page, slug), fullPage: 40, subject: isAuthor ? "" : text)), isDeep: isAuthor))
            // Headlines never carry the reporter's name, so sitemaps only serve subjects.
            if !isAuthor {
                plan.routes.append(ArchiveRoute(label: "arhiva", kind: .sitemaps(ProTVArchiveService.sitemapVolumes(for: period, now: now), perPage: 4),
                                                words: words, isDeep: true))
            }
        case .observator:
            let slug = ArchiveSearchProvider.topicSlug(text)
            plan.routes.append(ArchiveRoute(label: "subiect", kind: .listing(.init(
                endpoints: { ArchiveSearchProvider.endpoints(for: .observator, query: text, page: $0) },
                pager: (.p, slug), fullPage: 40, subject: isAuthor ? "" : text)), isDeep: isAuthor))
            if !isAuthor { plan.routes.append(ArchiveRoute(label: "arhiva", kind: .observatorSitemaps, words: words, isDeep: true)) }
        case .kanald:
            // The site search is closed to programs and `/?s=` answers with the homepage; the
            // sitemaps on cdn.knd.ro list every story since 2017.
            if !isAuthor {
                let volumes = kanalDVolumes(for: period, now: now)
                let current = volumes.filter { $0.closedSince(now: now) == nil }, past = volumes.filter { $0.closedSince(now: now) != nil }
                if !current.isEmpty { plan.routes.append(ArchiveRoute(label: "anul curent", kind: .sitemaps(current, perPage: 1), words: words)) }
                plan.routes.append(ArchiveRoute(label: "arhiva", kind: .sitemaps(past, perPage: 1), words: words, isDeep: true))
            }
        case .agerpres:
            // `/search` is closed to programs, so sections are read page by page and filtered.
            // Bylines are printed only inside the stories: author searches stay local.
            if !isAuthor {
                plan.isInterleaved = true
                plan.routes = DateArchiveProvider.agerpresSections.map { section in
                    ArchiveRoute(label: section, kind: .listing(.init(
                        endpoints: { page in DateArchiveProvider.agerpresSectionURL(section, page: page).map { [.init(url: $0, format: .html)] } ?? [] },
                        fullPage: 5, pagesPerDay: DateArchiveProvider.agerpresPagesPerDay(section), agerpresSection: section)), words: words)
                }
            }
        default:
            guard source.isWordPress else { return ArchivePlan() }
            plan.routes.append(search(source, query: query, pager: nil, fullPage: 90, isDeep: isAuthor))
        }
        return plan
    }

    /// The outlet's search. In an author search it finds stories that mention the name; their
    /// pages then say who signed them.
    private static func search(_ source: NewsSource, query: SearchQuery, pager: (ListingPager.Parameter, String)?, fullPage: Int, isDeep: Bool) -> ArchiveRoute {
        let text = query.trimmed, period = query.period
        // A search by relevance would scatter the years over the pages.
        let byDate = period != .allTime || query.sort != .relevance
        return ArchiveRoute(label: "căutare", kind: .listing(.init(
            endpoints: { ArchiveSearchProvider.endpoints(for: source, query: text, page: $0, period: period, byDate: byDate) },
            pager: pager, fullPage: fullPage, isSearch: true, subject: query.mode == .author ? "" : text)), isDeep: isDeep)
    }

    private static func authorPages(source: NewsSource, name: String, period: ArchiveDateFilter, lookups: Lookups) -> [ArchiveRoute] {
        func pages(_ slug: String, parameter: ListingPager.Parameter, fullPage: Int, group: Int?, checksHeading: Bool = false, pause: Duration? = nil,
                   url: @escaping @Sendable (Int) -> URL?) -> ArchiveRoute {
            ArchiveRoute(label: "pagina autorului", kind: .listing(.init(
                endpoints: { url($0).map { [.init(url: $0, format: .html)] } ?? [] },
                pager: (parameter, slug), fullPage: fullPage, checksHeading: checksHeading)), author: name, group: group, pause: pause)
        }
        let typed = AuthorQueryResolver.slugs(name)
        switch source {
        case .digi24:
            return typed.map { slug in
                pages(slug, parameter: .p, fullPage: 8, group: 1) { URL(string: "https://www.digi24.ro/autor/\(slug)" + ($0 > 1 ? "?p=\($0)" : "")) }
            }
        case .protv:
            let known = lookups.knownSlugs.map { slug in
                pages(slug, parameter: .page, fullPage: 40, group: typed.contains(slug) ? 1 : nil) { ProTVArchiveService.authorURL(slug: slug, page: $0) }
            }
            return known + typed.filter { !lookups.knownSlugs.contains($0) }.map { slug in
                pages(slug, parameter: .page, fullPage: 40, group: 1) { ProTVArchiveService.authorURL(slug: slug, page: $0) }
            }
        case .kanald:
            return typed.map { slug in
                pages(slug, parameter: .page, fullPage: 9, group: 1, checksHeading: true, pause: .seconds(10)) {
                    URL(string: "https://www.kanald.ro/autor/\(slug)/" + ($0 > 1 ? "?page=\($0)" : ""))
                }
            }
        case .observator:
            guard let page = lookups.observatorAuthorPage else { return [] }
            let slug = page.deletingPathExtension().lastPathComponent
            return [pages(slug, parameter: .p, fullPage: 40, group: 1, checksHeading: true) {
                $0 > 1 ? URL(string: page.absoluteString + "?p=\($0)") : page
            }]
        case .hotnews:
            guard let id = lookups.hotNewsAuthor else { return [] }
            return [ArchiveRoute(label: "pagina autorului", kind: .listing(.init(
                endpoints: { page in
                    ArchiveSearchProvider.hotNewsAuthorPostsURL(termID: id, page: page, period: period)
                        .map { [.init(url: $0, format: .wordpressJSON, isDateFiltered: true)] } ?? []
                }, fullPage: ArchiveSearchProvider.hotnewsPageSize)), author: name)]
        default:
            guard source.isWordPress else { return [] }
            let site = WordPressSite(source.homepageURL)
            if let id = lookups.wordPressAuthor {
                return [ArchiveRoute(label: "pagina autorului", kind: .listing(.init(
                    endpoints: { page in
                        site.postsURL(authorID: id, page: page, period: period).map { [.init(url: $0, format: .wordpressJSON, isDateFiltered: true)] } ?? []
                    }, fullPage: 90)), author: name)]
            }
            // The author list is often closed; the author's own feed usually is not.
            return typed.map { slug in
                ArchiveRoute(label: "pagina autorului", kind: .listing(.init(
                    endpoints: { page in site.authorFeedURL(slug: slug, page: page).map { [.init(url: $0, format: .rss)] } ?? [] },
                    fullPage: 8)), author: name, group: 1)
            }
        }
    }

    /// This year's section files, then one file per past year, newest first.
    static func kanalDVolumes(for period: ArchiveDateFilter, now: Date) -> [SitemapVolume] {
        let thisYear = CalendarDay(containing: now).year
        return (2017...max(2017, thisYear)).reversed().compactMap { year in
            guard let first = CalendarDay(year: year, month: 1, day: 1), let last = CalendarDay(year: year, month: 12, day: 31),
                  period.overlaps(first, last) else { return nil }
            let day = year == thisYear ? CalendarDay(containing: now) : last
            return SitemapVolume(urls: DateArchiveProvider.kanalDSitemapURLs(for: day, now: now), first: first, last: last)
        }
    }
}
