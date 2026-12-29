import Foundation

/// One way through an outlet's archive for one search: an author page, a topic, a search, its
/// sitemaps. An outlet usually has several, tried in order (see `ArchivePlan`).
struct ArchiveRoute: Sendable {
    enum Kind: Sendable {
        case listing(Listing)
        /// Sitemap files, newest first, a few in one step.
        case sitemaps([SitemapVolume], perStep: Int)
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
        /// A closer first guess of the page where a day is, for listings measured beforehand.
        var estimate: (@Sendable (_ day: Date, _ now: Date) -> Int)?
        /// The listing holds nothing older than this day.
        var begins: CalendarDay?
        /// Agerpres section, read by its own parser.
        var agerpresSection: String?
        /// The page is only right when its heading names the journalist (sites that answer an
        /// unknown address with some other page).
        var checksHeading = false
        /// The outlet's search: its first page always exists, so "404" there is a fault. A topic or
        /// an author the outlet does not have simply answers "404".
        var isSearch = false
        /// Știrile ProTV's video archive, read by its own parser.
        var isVideoArchive = false
        /// Pages read in one step (listings whose pages rarely hold a match).
        var pagesPerStep = 1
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
    /// Index of the route this one replaces: read only when that one does not exist, or while the
    /// site holds it back.
    var standsInFor: Int?
    /// Pause between two pages (Kanal D's robots.txt asks for 10 seconds between requests).
    var pause: Duration?
    /// Starts at this day even when no period was chosen (the older part of a long listing).
    var before: Date?
    /// Steps this route gets for every one of the others, when routes take turns.
    var turns = 1
    /// How much of it a search reads by itself: steps of a listing, files of a sitemap route. The rest
    /// is read when the person asks for older stories (`ArchiveCursor.goFurther`). nil: all of it.
    var allowance: Int?
    /// The route is this person's topic page (see `Article.taggedPerson`).
    var taggedPerson: String?
    /// Address of the journalist's page, for remembering whether the site has it.
    var authorSlug: String?

    /// The same route in another plan of the same search.
    var id: String {
        guard case .listing(let listing) = kind else { return label }
        return "\(label) \(listing.endpoints(1).first?.url.absoluteString ?? "")"
    }
}

/// Every route of one outlet for one search.
struct ArchivePlan: Sendable {
    var routes: [ArchiveRoute] = []
    /// The routes are parallel lists (Agerpres sections; Știrile ProTV's topics, sitemaps and
    /// videos): they are read in turns.
    var isInterleaved = false
    /// See `ArchivePlanner.Lookups.unlistedAuthor`.
    var unlistedAuthor: String?
    /// The site's own list of topics or reporters could not be read, so routes may be missing: when
    /// it is worth asking for the list again.
    var incompleteUntil: Date?
}

/// Where a search stands in an outlet's archive: which page of which route comes next. Handing it
/// back continues exactly there ("Încarcă articole mai vechi").
public struct ArchiveCursor: Hashable, Sendable {
    public struct Position: Hashable, Sendable {
        /// The next page of a listing.
        public var page = 1
        /// Files of a sitemap route already read, and those that did not answer the first time: they
        /// get another chance after all the others.
        public var files: Set<URL> = []
        public var lateFiles: Set<URL> = []
        /// None of the files left to read is on this Mac.
        public var needsDownloads = false
        public var isDone = false
        /// Its address does not exist.
        public var isMissing = false
        /// Steps spent on this route.
        public var reads = 0
        /// Files of a sitemap route asked of the site; those on this Mac cost nothing.
        public var asked = 0
        /// Stories this route gave so far.
        public var found = 0
        /// The page where the period starts was already looked up.
        public var isSeeked = false
        /// Pages met while looking for it whose stories were shown at once.
        public var glimpsed: Set<Int> = []
        /// Which of the route's alternative addresses answers.
        public var endpoint: Int?

        public init() {}
    }

    /// What else knows the outlet's stories, asked once per search while its own lists rest.
    public enum Substitute: Hashable, Sendable, CaseIterable {
        /// Everything NewsRo ever saw of the outlet (`ArticleStore`).
        case index
        /// Copies of the same lists in the Wayback Machine.
        case savedLists
        /// Stories saved by the Wayback Machine, found by the words of their address.
        case savedStories
    }

    public internal(set) var positions: [Position] = []
    public internal(set) var substitutes: Set<Substitute> = []
    /// How often the person asked for more than a search reads by itself.
    public private(set) var extensions = 0
    /// Which routes `positions` speaks of.
    private var routes: [String] = []

    public init() {}

    /// Starts at a given page of the first route.
    public init(page: Int) {
        var first = Position()
        first.page = max(1, page)
        positions = [first]
    }

    /// "Încarcă articole mai vechi": the routes that had read their share may go on.
    public mutating func goFurther() { extensions += 1 }

    private func hasReadItsShare(_ index: Int, of route: ArchiveRoute) -> Bool {
        guard let allowance = route.allowance else { return false }
        if case .sitemaps = route.kind { return positions[index].asked >= allowance + 12 * extensions }
        return positions[index].reads >= allowance + 4 * extensions
    }

    /// Makes `positions` follow the routes of `plan`. A search that began while the site rested has
    /// more of them once the site's own lists of topics and authors could be read.
    mutating func follow(_ plan: ArchivePlan) {
        let ids = plan.routes.map(\.id)
        guard ids != routes || positions.count != ids.count else { return }
        if !routes.isEmpty {
            let known = Dictionary(zip(routes, positions), uniquingKeysWith: { first, _ in first })
            positions = ids.map { known[$0] ?? Position() }
        }
        while positions.count < ids.count { positions.append(Position()) }
        routes = ids
    }

    /// The route to read next, nil when there is none (at this depth).
    /// - Parameter resting: routes the site holds back for now.
    ///   - isWhole: whether anything is left at all, also past what a search reads by itself.
    func next(in plan: ArchivePlan, deep: Bool, except resting: Set<Int> = [], isWhole: Bool = false) -> Int? {
        let open = plan.routes.indices.filter { index in
            guard !positions[index].isDone, !resting.contains(index), isWhole || !hasReadItsShare(index, of: plan.routes[index]) else { return false }
            if let other = plan.routes[index].standsInFor { return positions[other].isMissing || resting.contains(other) }
            guard let group = plan.routes[index].group else { return true }
            return !plan.routes.indices.contains { $0 != index && plan.routes[$0].group == group && positions[$0].found > 0 }
        }
        let quick = open.filter { !plan.routes[$0].isDeep }
        let foundQuickly = plan.routes.indices.contains { !plan.routes[$0].isDeep && positions[$0].found > 0 }
        let candidates = plan.isInterleaved && deep ? open : !quick.isEmpty ? quick : deep || !foundQuickly ? open : []
        func turn(_ index: Int) -> Int { positions[index].reads / max(1, plan.routes[index].turns) }
        return plan.isInterleaved ? candidates.min { (turn($0), $0) < (turn($1), $1) } : candidates.first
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
    /// The outlet's own lists rest until then: the search goes on without them, and they are read
    /// from where it stands once they answer again.
    public var limitedUntil: Date?
    /// Read on this Mac, without a request: not one of the pages the search was given.
    public var isFree = false
}

/// Which routes each outlet offers (addresses checked live and against robots.txt, Dec 2026).
enum ArchivePlanner {
    /// What had to be looked up online before the plan could be written.
    struct Lookups: Sendable {
        var hotNewsAuthor: Int?
        var wordPressAuthor: Int?
        /// `https://observatornews.ro/autori/<nume>-id<N>.html`
        var observatorAuthorPages: [URL] = []
        /// Author slugs of the outlet's own list that fit the name.
        var knownSlugs: [String] = []
        /// The outlet has no page for this name: its possible addresses were all tried before.
        var hasNoAuthorPage = false
        /// A name the outlet's own list does not have: what comes of the addresses it could make is
        /// worth remembering.
        var unlistedAuthor: String?
        /// Every list the plan needs could be read.
        var isWhole = true
        /// One of them exists and did not answer now.
        var isUnanswered = false
        /// Știrile ProTV topics that answer the words; nil when the list could not be read.
        var topics: ProTVArchiveService.Topics?
    }

    static func plan(source: NewsSource, query: SearchQuery, lookups: Lookups = Lookups(), now: Date = .now) -> ArchivePlan {
        let text = query.trimmed, period = query.period
        let words = SearchMatcher.terms(text)
        guard !words.isEmpty else { return query.isBrowsing ? browsePlan(source: source, query: query, now: now) : ArchivePlan() }
        let isAuthor = query.mode == .author
        var plan = ArchivePlan()

        if isAuthor, source != .protv { plan.routes += authorPages(source: source, name: text, period: period, lookups: lookups) }

        switch source {
        case .digi24:
            // `/cautare` is open to programs (robots.txt), 10 a page, newest first, back to 2014.
            plan.routes.append(search(source, query: query, pager: (.p, "cautare"), fullPage: 8, isDeep: isAuthor))
        case .hotnews:
            plan.routes.append(search(source, query: query, pager: nil, fullPage: ArchiveSearchProvider.hotnewsPageSize, isDeep: isAuthor))
        case .protv:
            plan.isInterleaved = true
            plan.routes = protvRoutes(query: query, words: words, lookups: lookups, now: now)
            plan.unlistedAuthor = lookups.unlistedAuthor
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
                if !current.isEmpty { plan.routes.append(ArchiveRoute(label: "anul curent", kind: .sitemaps(current, perStep: 1), words: words)) }
                plan.routes.append(ArchiveRoute(label: "arhiva", kind: .sitemaps(past, perStep: 1), words: words, isDeep: true))
            }
        case .agerpres:
            // `/search` is closed to programs, so sections are read page by page and filtered.
            // Bylines are printed only inside the stories: author searches stay local.
            if !isAuthor {
                plan.isInterleaved = true
                plan.routes = agerpresSections(words: words)
            }
        default:
            guard source.isWordPress else { return ArchivePlan() }
            plan.routes.append(search(source, query: query, pager: nil, fullPage: 90, isDeep: isAuthor))
        }
        return plan
    }

    // MARK: Știrile ProTV

    /// The site gives only so many pages at a time (`ProTVRequestPacer`), so what a page may hold
    /// decides its turn: the reporter's or the subject's own pages, 48 stories each; the month files,
    /// some 3,000 headlines each and nothing at all once on this Mac.
    ///
    /// Every search ends by itself. From 2017 on, the month files of a period name every headline of
    /// it, so with the subject's own list they are all there is to read. The long lists, where a page
    /// rarely has a match and a year has hundreds, are left to "Încarcă articole mai vechi"
    /// (`ArchiveRoute.allowance`).
    private static func protvRoutes(query: SearchQuery, words: [String], lookups: Lookups, now: Date) -> [ArchiveRoute] {
        let period = query.period, isAuthor = query.mode == .author
        let beforeSitemaps = ProTVArchiveService.firstSitemapMonth.start
        var routes: [ArchiveRoute] = []

        // Reporters have pages of their own since November 2020. Typed among all fields, the words are
        // a name only when the site's own list says so.
        let isReporter = !isAuthor && !lookups.knownSlugs.isEmpty
        if isAuthor || isReporter, period.end.map({ $0 > ProTVArchiveService.firstSignedDay.start }) ?? true {
            routes = authorPages(source: .protv, name: query.trimmed, period: period, lookups: lookups)
            for index in routes.indices { routes[index].turns = 3 }
        }
        let hasOwnPage = !routes.isEmpty

        func topic(_ slug: String, pagesPerStep: Int = 1) -> ArchiveRoute {
            ArchiveRoute(label: "subiect", kind: .listing(.init(
                endpoints: { page in ProTVArchiveService.topicURL(slug: slug, page: page).map { [.init(url: $0, format: .html)] } ?? [] },
                pager: (.page, slug), fullPage: 40, begins: ProTVTimeline.firstDay, pagesPerStep: pagesPerStep)))
        }
        // The slug as typed stays when the topic list could not be read.
        let topics = lookups.topics ?? .init(whole: [words.joined(separator: "-")])
        // The month files hold every headline of the period: two topics add what headlines do not say.
        let isInFiles = period.start.map { $0 >= beforeSitemaps } ?? false
        for (index, slug) in topics.whole.prefix(isInFiles && !isAuthor ? 2 : 3).enumerated() {
            var route = topic(slug)
            route.turns = index == 0 && !isInFiles ? 2 : 1
            route.allowance = isInFiles ? (index == 0 ? 3 : 1) : index == 0 ? 4 : 2
            // Every topic with all the words belongs to the quick reading: the first is often the words
            // as typed, which may hold little or nothing of the years asked for ("basescu" beside
            // "traian-basescu"). A reporter's is about them; it is all there is from before their page.
            route.isDeep = isAuthor && hasOwnPage
            // Stories filed by the site under the reporter's name.
            if isAuthor { route.taggedPerson = AuthorNormalizer.name(fromAuthorSlug: slug) }
            routes.append(route)
        }

        let volumes = ProTVArchiveService.sitemapVolumes(for: period, now: now)
        guard !isAuthor else {
            // A reporter or presenter is often named only inside the story. With a period chosen, every
            // story of it is listed and its page read for the credit (`SignOff`). A year is some 35,000
            // pages, so this is done for a month at most.
            guard period.isAboutAMonth else { return routes }
            if !volumes.isEmpty { routes.append(ArchiveRoute(label: "toate știrile", kind: .sitemaps(volumes, perStep: 1), isDeep: true)) }
            // Before the month files a month is some 80 pages of the list.
            if period.start.map({ $0 < beforeSitemaps }) ?? false {
                var route = everything()
                route.isDeep = true
                routes.append(route)
            }
            return routes
        }

        // Headlines never carry the reporter's name, so the month files serve subjects only.
        if !volumes.isEmpty {
            // For a past period four files name every headline of its last months at once, while a list
            // has to be looked through for the page where the period begins. Of what is new, the
            // subject's own list has it first.
            let place = isReporter ? routes.count : period.isPast(now: now) ? 0 : min(routes.count, 1)
            // Without a period there are more than a hundred: the last year's, then more on request.
            // The files of a whole year come before the subject's second page: they fit in what the site
            // gives at once, and with them nearly every story is there.
            routes.insert(ArchiveRoute(label: "arhiva", kind: .sitemaps(volumes, perStep: 4), words: words, turns: isInFiles && place == 0 ? 3 : 1,
                                       allowance: period == .allTime ? 12 : 24), at: place)
        }
        // "accident" and "brasov" for "accident brasov": only where no file has the headlines.
        for slug in isInFiles || topics.isListed && period == .allTime ? [] : topics.partial {
            var route = topic(slug, pagesPerStep: 2)
            route.words = words
            route.isDeep = topics.isListed
            route.turns = 3
            route.allowance = 3
            routes.append(route)
        }
        // The month files begin in 2017; before that "Ultimele știri" holds every headline, 700 to 1,000
        // pages a year. A few days of it are read at once, a longer period with "Cercetare profundă".
        // With no period it is left for words that no topic covers.
        if let start = period.start, let end = period.end, start < beforeSitemaps {
            var route = everything(words: words)
            route.isDeep = end.timeIntervalSince(start) > 4 * 24 * 3600
            route.turns = 2
            // Hours of reading for a year. A look at its end, where nothing else can answer.
            if route.isDeep { route.allowance = topics.isListed || !topics.partial.isEmpty ? 0 : 2 }
            routes.append(route)
        } else if period == .allTime, !topics.isListed, topics.partial.isEmpty {
            var route = everything(words: words)
            route.isDeep = true
            route.before = beforeSitemaps
            route.allowance = 0
            routes.append(route)
        }
        // Every clip since 2008, matched by its headline, which never names its reporter; hundreds of
        // pages to a year. With no period chosen it is read from both ends of what the month files
        // cover: today's clips, and those from before 2017. A clip of a period the month files cover has
        // its story there.
        if !isReporter, !isInFiles {
            let videos = ArchiveRoute(label: "arhiva video", kind: .listing(.init(
                endpoints: { page in ProTVArchiveService.videoArchiveURL(page: page).map { [.init(url: $0, format: .html)] } ?? [] },
                pager: (.page, "arhiva"), fullPage: 20,
                estimate: { ProTVArchiveService.videoArchivePage(of: $0, now: $1) }, isVideoArchive: true)), words: words, isDeep: true, allowance: 0)
            routes.append(videos)
            if period == .allTime {
                var older = videos
                older.label = "arhiva video 2008–2016"
                older.before = beforeSitemaps
                routes.append(older)
            }
        }
        // The chosen parts of the site have lists of their own, back to their first story.
        let parts = query.subsites.sorted().compactMap(ProTVEcosystemRegistry.subsite(id:)).compactMap { part($0, words: words) }
        return parts + routes
    }

    // MARK: Lists of everything

    /// "Ultimele știri" of Știrile ProTV, back to July 2008.
    private static func everything(words: [String] = []) -> ArchiveRoute {
        ArchiveRoute(label: "Ultimele știri", kind: .listing(.init(
            endpoints: { page in ProTVTimeline.url(page: page).map { [.init(url: $0, format: .html)] } ?? [] },
            pager: (.page, ProTVTimeline.path), fullPage: 40,
            estimate: { ProTVTimeline.estimate(before: $0, now: $1) }, pagesPerStep: 2)), words: words)
    }

    /// The list of one part of the Știrile ProTV site, nil when it has none.
    private static func part(_ part: ProTVSubsite, words: [String]) -> ArchiveRoute? {
        guard let pattern = part.archivePathPattern, !part.isVideoVertical, let last = pattern.prefix(while: { $0 != "?" }).split(separator: "/").last else { return nil }
        return ArchiveRoute(label: part.displayName, kind: .listing(.init(
            endpoints: { page in part.archiveURL(page: page).map { [.init(url: $0, format: .html)] } ?? [] },
            pager: (.page, String(last)), fullPage: 40, begins: ProTVTimeline.firstDay, pagesPerStep: 2)), words: words, turns: 3)
    }

    /// Every story of a period, or of a part of the Știrile ProTV site, when no word was typed
    /// ("decembrie 2014").
    private static func browsePlan(source: NewsSource, query: SearchQuery, now: Date) -> ArchivePlan {
        let period = query.period
        var plan = ArchivePlan()
        switch source {
        case .protv:
            // Interleaved: with several parts chosen, each shows its first stories.
            plan.isInterleaved = true
            let parts = query.subsites.sorted().compactMap(ProTVEcosystemRegistry.subsite(id:))
            plan.routes = parts.compactMap { part($0, words: []) }
            // Some parts lost their lists; their stories are among all the others.
            if period != .allTime, parts.isEmpty || plan.routes.count < parts.count {
                plan.routes.append(everything())
            } else if period != .allTime, parts.count == 1 {
                // The same, should the list not answer.
                var other = everything()
                other.standsInFor = 0
                plan.routes.append(other)
            }
            // While the site holds its lists back the month files name every story, headline and day.
            let volumes = ProTVArchiveService.sitemapVolumes(for: period, now: now)
            if !volumes.isEmpty, !plan.routes.isEmpty {
                plan.routes.append(ArchiveRoute(label: "arhiva", kind: .sitemaps(volumes, perStep: 1), standsInFor: 0))
            }
        case .digi24:
            let volumes = SitemapVolume.months(from: DateArchiveProvider.digi24FirstDay, period: period, now: now) { DateArchiveProvider.digi24SitemapURL(for: $0) }
            plan.routes.append(ArchiveRoute(label: "arhiva", kind: .sitemaps(volumes, perStep: 1)))
        case .observator:
            plan.routes.append(ArchiveRoute(label: "arhiva", kind: .observatorSitemaps))
        case .kanald:
            plan.routes.append(ArchiveRoute(label: "arhiva", kind: .sitemaps(kanalDVolumes(for: period, now: now), perStep: 1)))
        case .agerpres:
            plan.isInterleaved = true
            plan.routes = agerpresSections(words: [])
        default:
            guard source == .hotnews || source.isWordPress else { return plan }
            let site = WordPressSite(source.homepageURL)
            plan.routes.append(ArchiveRoute(label: "arhiva", kind: .listing(.init(
                endpoints: { page in site.periodURL(period, page: page).map { [.init(url: $0, format: .wordpressJSON, isDateFiltered: true)] } ?? [] }, fullPage: 90))))
        }
        return plan
    }

    private static func agerpresSections(words: [String]) -> [ArchiveRoute] {
        DateArchiveProvider.agerpresSections.map { section in
            ArchiveRoute(label: section, kind: .listing(.init(
                endpoints: { page in DateArchiveProvider.agerpresSectionURL(section, page: page).map { [.init(url: $0, format: .html)] } ?? [] },
                fullPage: 5, pagesPerDay: DateArchiveProvider.agerpresPagesPerDay(section), agerpresSection: section)), words: words)
        }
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
        func pages(_ slug: String, parameter: ListingPager.Parameter, fullPage: Int, group: Int?, begins: CalendarDay? = nil, checksHeading: Bool = false,
                   pause: Duration? = nil, url: @escaping @Sendable (Int) -> URL?) -> ArchiveRoute {
            ArchiveRoute(label: "pagina autorului", kind: .listing(.init(
                endpoints: { url($0).map { [.init(url: $0, format: .html)] } ?? [] },
                pager: (parameter, slug), fullPage: fullPage, begins: begins, checksHeading: checksHeading)), author: name, group: group, pause: pause)
        }
        let typed = AuthorQueryResolver.slugs(name)
        switch source {
        case .digi24:
            return typed.map { slug in
                pages(slug, parameter: .p, fullPage: 8, group: 1) { URL(string: "https://www.digi24.ro/autor/\(slug)" + ($0 > 1 ? "?p=\($0)" : "")) }
            }
        case .protv:
            // The addresses the site itself lists. Only when it lists none are those the name could
            // make tried, one after the other, and what comes of it is remembered (`author_pages`).
            let isListed = !lookups.knownSlugs.isEmpty
            let slugs = isListed ? lookups.knownSlugs : lookups.hasNoAuthorPage ? [] : typed
            return slugs.map { slug in
                var route = pages(slug, parameter: .page, fullPage: 40, group: isListed ? nil : 1, begins: ProTVArchiveService.firstSignedDay) {
                    ProTVArchiveService.authorURL(slug: slug, page: $0)
                }
                route.authorSlug = slug
                return route
            }
        case .kanald:
            return typed.map { slug in
                pages(slug, parameter: .page, fullPage: 9, group: 1, checksHeading: true, pause: .seconds(10)) {
                    URL(string: "https://www.kanald.ro/autor/\(slug)/" + ($0 > 1 ? "?page=\($0)" : ""))
                }
            }
        case .observator:
            return lookups.observatorAuthorPages.map { page in
                pages(page.deletingPathExtension().lastPathComponent, parameter: .p, fullPage: 40, group: 1, checksHeading: true) {
                    $0 > 1 ? URL(string: page.absoluteString + "?p=\($0)") : page
                }
            }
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
