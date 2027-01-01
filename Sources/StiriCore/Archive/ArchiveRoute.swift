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
        /// Wayback Machine CDX server-side keyword search by year (2008–2016, zero requests to the outlet).
        case wayback(years: [Int])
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
        /// With what that section shows of others.
        var isWholeSection = false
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
    /// Ends there: older stories belong to another route of the same list (`ArchivePlanner.stretches`).
    var since: Date?
    /// The list this route reads a stretch of, when several routes share it.
    var list: String?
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
        let address = "\(label) \(listing.endpoints(1).first?.url.absoluteString ?? "")"
        return list == nil ? address : "\(address) \(since?.timeIntervalSince1970 ?? 0)"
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
    /// Years of an author search that may be asked of others when the outlet's own pages have nothing
    /// signed in them (`ArchiveSearchService.discover`); `ArchivePlanner.anyYear` without a period.
    var years: [Int] = []
    /// Why reading every route would still not be everything.
    var limit: String?
    var period: ArchiveDateFilter?
}

/// A stretch of the period in which a reporter's own page, read around it, lists nothing.
public struct ArchiveGap: Hashable, Sendable {
    public var first: CalendarDay
    public var last: CalendarDay
    /// The last story listed before it and the first one after it, when the page has them.
    public var before: CalendarDay?
    public var after: CalendarDay?

    public init(first: CalendarDay, last: CalendarDay, before: CalendarDay? = nil, after: CalendarDay? = nil) {
        self.first = first
        self.last = last
        self.before = before
        self.after = after
    }

    /// "2022", or the days of a shorter stretch.
    public var label: String {
        first.month == 1 && first.day == 1 && last.month == 12 && last.day == 31
            ? (first.year == last.year ? String(first.year) : "\(first.year)–\(last.year)") : ArchiveDateFilter.customRange(from: first, to: last).label
    }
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
        /// The nearest stories met outside the stretch this route reads.
        public var nearestAfter: Date?
        public var nearestBefore: Date?

        public init() {}

        /// Keeps the nearest stories on either side of a stretch.
        mutating func note(_ dates: [Date], before start: Date?, after end: Date?) {
            if let start, let nearest = dates.filter({ $0 < start }).max() { nearestBefore = max(nearestBefore ?? nearest, nearest) }
            if let end, let nearest = dates.filter({ $0 >= end }).min() { nearestAfter = min(nearestAfter ?? nearest, nearest) }
        }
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
    /// Dated stories found so far, by year.
    public internal(set) var foundYears: [Int: Int] = [:]
    /// What others know of the years the outlet's own pages left empty.
    public internal(set) var discovery = AuthorDiscovery()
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

    /// Counts what is known to be the reporter's by year; a story that only mentions them is not.
    mutating func count(_ articles: [Article], by name: String) {
        for article in articles where article.hasVerifiedDate && (AuthorQueryResolver.matches(article.author, query: name) || AuthorQueryResolver.matches(article.taggedPerson, query: name)) {
            foundYears[CalendarDay(containing: article.publishedAt).year, default: 0] += 1
        }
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
            // The list is not there, whatever part of it another route wants.
            if let list = plan.routes[index].list, plan.routes.indices.contains(where: { plan.routes[$0].list == list && positions[$0].isMissing }) { return false }
            if let other = plan.routes[index].standsInFor { return positions[other].isMissing || resting.contains(other) }
            guard let group = plan.routes[index].group else { return true }
            return !plan.routes.indices.contains { $0 != index && plan.routes[$0].group == group && positions[$0].found > 0 && (plan.routes[index].list == nil || plan.routes[$0].list != plan.routes[index].list) }
        }
        let quick = open.filter { !plan.routes[$0].isDeep }
        let foundQuickly = plan.routes.indices.contains { !plan.routes[$0].isDeep && positions[$0].found > 0 }
        let candidates = plan.isInterleaved && deep ? open : !quick.isEmpty ? quick : deep || !foundQuickly ? open : []
        func turn(_ index: Int) -> Int { positions[index].reads / max(1, plan.routes[index].turns) }
        guard let next = plan.isInterleaved ? candidates.min(by: { (turn($0), $0) < (turn($1), $1) }) : candidates.first else { return nil }
        // The years of one list take turns, page by page: each shows something before any is read further.
        // A quick look reads on from the newest.
        guard deep, let list = plan.routes[next].list else { return next }
        return candidates.filter { plan.routes[$0].list == list }.min { (positions[$0].reads, $0) < (positions[$1].reads, $1) }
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
    /// Stretches of the period in which the reporter's own page lists nothing.
    public var gaps: [ArchiveGap] = []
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
        plan.unlistedAuthor = lookups.unlistedAuthor
        plan.period = period

        if isAuthor {
            if source != .protv { plan.routes += authorPages(source: source, name: text, period: period, lookups: lookups, now: now) }
            plan.years = askedYears(of: period, now: now)
        }

        switch source {
        case .digi24:
            // `/cautare` is open to programs (robots.txt), 10 a page, newest first, back to 2014.
            plan.routes.append(search(source, query: query, pager: (.p, "cautare"), fullPage: 8, isDeep: isAuthor))
        case .hotnews:
            plan.routes.append(search(source, query: query, pager: nil, fullPage: ArchiveSearchProvider.hotnewsPageSize, isDeep: isAuthor))
        case .protv:
            plan.isInterleaved = true
            plan.routes = protvRoutes(query: query, words: words, lookups: lookups, now: now)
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
            // Bylines are printed only inside the stories and nobody has a page of their own: an author
            // search has only what others know (`plan.years`).
            if isAuthor {
                plan.limit = "Agerpres nu are pagini de autor: apar doar știrile semnate pe care le cunoaște Google News"
            } else {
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
            routes = authorPages(source: .protv, name: query.trimmed, period: period, lookups: lookups, now: now)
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
        // Before 2017 (no monthly sitemaps): Wayback Machine CDX searches every stirileprotv.ro URL
        // slug server-side by keyword, with zero requests to stirileprotv.ro.
        if !words.isEmpty {
            let lastPreSitemapYear = ProTVArchiveService.firstSitemapMonth.year - 1
            let years = (TitleArchive.firstWaybackYear...lastPreSitemapYear).reversed().filter { year in
                guard let first = CalendarDay(year: year, month: 1, day: 1),
                      let last = CalendarDay(year: year, month: 12, day: 31) else { return false }
                return period.overlaps(first, last)
            }
            if !years.isEmpty {
                let isOnlyAllTime = period == .allTime && !volumes.isEmpty
                routes.append(ArchiveRoute(label: "Wayback 2008–2016", kind: .wayback(years: years), words: words,
                                           isDeep: isOnlyAllTime, turns: 2, allowance: isOnlyAllTime ? 3 : nil))
            }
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

    /// Where a journalist's story of a known day is looked for, the likeliest first: the lists that still
    /// reach 2020 (measured December 2026; "social-extern", "cultura" and others end in 2025).
    static let agerpresWholeSections = ["social", "sanatate", "politic", "politic-extern", "economic", "justitie", "documentare"]

    static func agerpresSections(_ sections: [String] = DateArchiveProvider.agerpresSections, words: [String], isWhole: Bool = false) -> [ArchiveRoute] {
        sections.map { section in
            ArchiveRoute(label: section, kind: .listing(.init(
                endpoints: { page in DateArchiveProvider.agerpresSectionURL(section, page: page).map { [.init(url: $0, format: .html)] } ?? [] },
                fullPage: 5, pagesPerDay: DateArchiveProvider.agerpresPagesPerDay(section), agerpresSection: section, isWholeSection: isWhole)), words: words)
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

    // MARK: Journalists

    /// The first year an author search looks at on its own; what is older is one stretch.
    static let firstYearApart = 2020
    /// Stands for "at any time" in `ArchivePlan.years`.
    static let anyYear = 0

    /// The parts of a period a journalist's page is read in, side by side, newest first. Read from its
    /// newest page on, the page of someone who writes every day never gets to the older years: twelve
    /// pages of Știrile ProTV are half a year. A period of up to a year is one part.
    static func stretches(of period: ArchiveDateFilter, now: Date) -> [ArchiveDateFilter] {
        let today = CalendarDay(containing: now)
        let first = period.firstDay ?? CalendarDay.literal(ArchiveDateFilter.earliestYear, 1, 1), last = min(period.lastDay ?? today, CalendarDay.literal(today.year, 12, 31))
        guard first <= last, first.year < last.year, DateArchiveProvider.daysBetween(first, last) > 366 else { return [period] }
        // Outside "Oricând" the older years were asked for by name.
        let apart = max(first.year, period == .allTime ? firstYearApart : last.year - 9)
        var parts: [ArchiveDateFilter] = (apart...last.year).reversed().map { year in
            let from = max(first, CalendarDay.literal(year, 1, 1)), to = min(last, CalendarDay.literal(year, 12, 31))
            return from.month == 1 && from.day == 1 && to.month == 12 && to.day == 31 ? .year(year) : .customRange(from: from, to: to)
        }
        if first.year < apart { parts.append(.customRange(from: first, to: CalendarDay.literal(apart - 1, 12, 31))) }
        return parts
    }

    /// The years worth asking others about when the outlet's own pages leave them empty.
    static func askedYears(of period: ArchiveDateFilter, now: Date) -> [Int] {
        guard let years = ArchiveSearchService.years(of: period, now: now) else { return [anyYear] }
        return Array(years.reversed().prefix(10))
    }

    /// - Parameter lookups: the addresses known for the name; without any, those it could make are tried.
    private static func authorPages(source: NewsSource, name: String, period: ArchiveDateFilter, lookups: Lookups, now: Date) -> [ArchiveRoute] {
        let parts = stretches(of: period, now: now)
        /// The same list once for every stretch, in the order of the lists.
        func apart(_ lists: [ArchiveRoute]) -> [ArchiveRoute] {
            guard parts.count > 1 else { return lists }
            return lists.flatMap { list in
                parts.compactMap { part in
                    guard case .listing(let listing) = list.kind else { return nil }
                    if let begins = listing.begins, let last = part.lastDay, last < begins { return nil }
                    var route = list
                    route.list = list.id
                    route.since = part.start
                    route.before = part.isPast(now: now) ? part.end : nil
                    return route
                }
            }
        }
        func pages(_ slug: String, parameter: ListingPager.Parameter, fullPage: Int, group: Int?, begins: CalendarDay? = nil, checksHeading: Bool = false,
                   pause: Duration? = nil, url: @escaping @Sendable (Int) -> URL?) -> ArchiveRoute {
            ArchiveRoute(label: "pagina autorului", kind: .listing(.init(
                endpoints: { url($0).map { [.init(url: $0, format: .html)] } ?? [] },
                pager: (parameter, slug), fullPage: fullPage, begins: begins, checksHeading: checksHeading)), author: name, group: group, pause: pause)
        }
        /// The addresses the site is known to have. Only when it has none are those the name could make
        /// tried, one after the other, and what comes of it is remembered (`author_pages`).
        let isKnown = !lookups.knownSlugs.isEmpty, typed = AuthorQueryResolver.slugs(name)
        let slugs = isKnown ? lookups.knownSlugs : lookups.hasNoAuthorPage ? [] : typed
        func remembered(_ route: ArchiveRoute, _ slug: String) -> ArchiveRoute {
            var route = route
            route.authorSlug = slug
            return route
        }
        switch source {
        case .digi24:
            return apart(slugs.map { slug in
                remembered(pages(slug, parameter: .p, fullPage: 8, group: 1) { URL(string: "https://www.digi24.ro/autor/\(slug)" + ($0 > 1 ? "?p=\($0)" : "")) }, slug)
            })
        case .protv:
            return apart(slugs.map { slug in
                remembered(pages(slug, parameter: .page, fullPage: 40, group: isKnown ? nil : 1, begins: ProTVArchiveService.firstSignedDay) {
                    ProTVArchiveService.authorURL(slug: slug, page: $0)
                }, slug)
            })
        case .kanald:
            return apart(slugs.map { slug in
                remembered(pages(slug, parameter: .page, fullPage: 9, group: 1, checksHeading: true, pause: .seconds(10)) {
                    URL(string: "https://www.kanald.ro/autor/\(slug)/" + ($0 > 1 ? "?page=\($0)" : ""))
                }, slug)
            })
        case .observator:
            return apart(lookups.observatorAuthorPages.map { page in
                pages(page.deletingPathExtension().lastPathComponent, parameter: .p, fullPage: 40, group: 1, checksHeading: true) {
                    $0 > 1 ? URL(string: page.absoluteString + "?p=\($0)") : page
                }
            })
        case .hotnews:
            guard let id = lookups.hotNewsAuthor else { return [] }
            return dated(parts, list: "autor \(id)", name: name, fullPage: ArchiveSearchProvider.hotnewsPageSize, isAnyTime: period == .allTime) { part, page in
                ArchiveSearchProvider.hotNewsAuthorPostsURL(termID: id, page: page, period: part)
            }
        default:
            guard source.isWordPress else { return [] }
            let site = WordPressSite(source.homepageURL)
            if let id = lookups.wordPressAuthor {
                return dated(parts, list: "autor \(id)", name: name, fullPage: 90, isAnyTime: period == .allTime) { part, page in site.postsURL(authorID: id, page: page, period: part) }
            }
            // The author list is often closed; the author's own feed usually is not.
            return typed.map { slug in
                ArchiveRoute(label: "pagina autorului", kind: .listing(.init(
                    endpoints: { page in site.authorFeedURL(slug: slug, page: page).map { [.init(url: $0, format: .rss)] } ?? [] },
                    fullPage: 8)), author: name, group: 1)
            }
        }
    }

    /// The posts of one author from a site that takes the dates in the question itself. At any time the first
    /// question is for the newest ones, whenever that was.
    private static func dated(_ parts: [ArchiveDateFilter], list: String, name: String, fullPage: Int, isAnyTime: Bool,
                              url: @escaping @Sendable (_ part: ArchiveDateFilter, _ page: Int) -> URL?) -> [ArchiveRoute] {
        let parts = isAnyTime && parts.count > 1 ? [.allTime] + parts.dropFirst() : parts
        return parts.map { part in
            var route = ArchiveRoute(label: "pagina autorului", kind: .listing(.init(
                endpoints: { page in url(part, page).map { [.init(url: $0, format: .wordpressJSON, isDateFiltered: true)] } ?? [] }, fullPage: fullPage)), author: name)
            if parts.count > 1 {
                route.list = list
                route.since = part.start
                route.before = part.end
            }
            return route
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
