import Foundation

/// Where an author search stands with what others know of the years an outlet's own pages leave empty.
public struct AuthorDiscovery: Hashable, Sendable {
    /// A story somebody else knows of: its headline and day, not yet its address.
    struct Lead: Hashable, Sendable {
        var title: String
        var day: CalendarDay
    }

    /// Files, days or questions spent on finding addresses in one search, and as many again each time
    /// older stories are asked for.
    static let allowance = 6

    /// Years Google News was asked about, and years whose saved author pages were read.
    var asked: Set<Int> = []
    var copied: Set<Int> = []
    var leads: [Lead] = []
    /// Steps spent on `leads`.
    var spent = 0
    /// Agerpres sections their stories were found in so far, and how many.
    var sections: [String: Int] = [:]

    public init() {}

    /// Years nothing was found in and nobody was asked about yet, newest first.
    func open(_ years: [Int], foundYears: [Int: Int], except done: Set<Int>) -> [Int] {
        years.filter { year in
            !done.contains(year) && (year == ArchivePlanner.anyYear ? foundYears.isEmpty : foundYears[year, default: 0] == 0)
        }
    }

    func hasMore(for plan: ArchivePlan, foundYears: [Int: Int]) -> Bool {
        !leads.isEmpty || !open(plan.years, foundYears: foundYears, except: asked).isEmpty
    }
}

/// What finds a journalist's stories in years their outlet lists none: Google News, asked once for a
/// year and for all outlets together, and the copies the Wayback Machine made of their page then.
///
/// Google gives a headline and a day, never the address, so the story is looked up in the outlet's own
/// files. It is shown only once its own page names the journalist
/// (`Article.pendingAuthorVerification`): Google also finds stories that merely mention them.
extension ArchiveSearchService {
    struct Discovery {
        var articles: [Article] = []
        var note = "verificare arhivă și semnături"
        var isFree = false
        var failure: String?
    }

    /// Saved pages of one journalist read for one year.
    private static let savedPages = 4
    private static let patience: Duration = .seconds(30)
    /// Listing pages of one Agerpres section read for one day.
    private static let agerpresPages = 6
    /// Days looked up there before giving up on a journalist none of whose stories was found.
    private static let agerpresDays = 2

    /// The next thing worth trying; nil when there is none.
    func discover(source: NewsSource, plan: ArchivePlan, cursor: inout ArchiveCursor, query: SearchQuery, now: Date) async -> Discovery? {
        let name = query.trimmed
        guard discovers, !plan.years.isEmpty, NewsSource.allCases.contains(source), AuthorQueryResolver.words(name).count > 1 else { return nil }
        if !cursor.discovery.leads.isEmpty {
            guard cursor.discovery.spent < AuthorDiscovery.allowance * (1 + cursor.extensions) else { return nil }
            cursor.discovery.spent += 1
            return Discovery(articles: await addresses(for: &cursor.discovery, source: source, period: query.period, now: now))
        }
        // Copies of their own page say who signed what; Google only where a name stands.
        if recovery != nil, let year = cursor.discovery.open(plan.years, foundYears: cursor.foundYears, except: cursor.discovery.copied).first {
            cursor.discovery.copied.insert(year)
            let found = await savedPages(of: plan, except: Set(plan.routes.indices.filter { cursor.positions[$0].isMissing }), source: source, year: year, period: query.period, now: now)
            return Discovery(articles: found, note: "copii ale paginii autorului din Wayback Machine", isFree: found.isEmpty)
        }
        guard let news, let year = cursor.discovery.open(plan.years, foundYears: cursor.foundYears, except: cursor.discovery.asked).first else { return nil }
        cursor.discovery.asked.insert(year)
        let sites = NewsSource.allCases.map(NewsSearchURL.domain(of:))
        do {
            let stories = try await news.stories(naming: name, sites: sites, year: year == ArchivePlanner.anyYear ? nil : year, now: now)
            cursor.discovery.leads = Self.leads(in: stories, source: source, period: query.period)
        } catch {
            if Task.isCancelled { return nil }
            // Where Google is the only way in, no answer is not "nothing found".
            guard plan.routes.isEmpty else { return Discovery(isFree: true) }
            cursor.discovery.asked.remove(year)
            return Discovery(isFree: true, failure: (error as? NewsSearchFailure)?.message ?? Self.noAnswer)
        }
        return Discovery(isFree: true)
    }

    /// Stories of this very outlet (stirileprotv.ro, never protv.md) with a day inside the period.
    static func leads(in stories: [NewsSearchResult], source: NewsSource, period: ArchiveDateFilter) -> [AuthorDiscovery.Lead] {
        let domain = NewsSearchURL.domain(of: source)
        var seen = Set<AuthorDiscovery.Lead>()
        return stories.compactMap { story in
            guard story.domain == domain, let date = story.published?.date, period.contains(date), SearchMatcher.terms(story.title).count >= 3 else { return nil }
            let lead = AuthorDiscovery.Lead(title: story.title, day: CalendarDay(containing: date))
            return seen.insert(lead).inserted ? lead : nil
        }.sorted { ($0.day, $0.title) > ($1.day, $1.title) }
    }

    // MARK: Addresses

    /// Looks the next few leads up in the outlet's own files or lists, and takes them off the list
    /// whether they were there or not.
    private func addresses(for discovery: inout AuthorDiscovery, source: NewsSource, period: ArchiveDateFilter, now: Date) async -> [Article] {
        let leads = discovery.leads
        if source == .agerpres {
            // The day most of them are from.
            let days = Dictionary(grouping: leads, by: \.day)
            guard let day = days.max(by: { ($0.value.count, $0.key) < ($1.value.count, $1.key) })?.key else { return [] }
            discovery.leads.removeAll { $0.day == day }
            let found = await agerpres(days[day] ?? [], on: day, sections: &discovery.sections, now: now)
            // Some of its sections are listed for a year only: whoever wrote for those is not found by more reading.
            if discovery.spent >= Self.agerpresDays, discovery.sections.isEmpty { discovery.leads = [] }
            return found
        }
        if source == .hotnews || source.isWordPress {
            let lead = discovery.leads.removeFirst()
            guard let url = ArchiveSearchProvider.endpoints(for: source, query: SearchMatcher.terms(lead.title).prefix(8).joined(separator: " "), page: 1,
                                                           period: .customRange(from: lead.day.adding(days: -1), to: lead.day.adding(days: 1)), byDate: true).first?.url,
                  let data = try? await client.data(from: url, within: perSourceTimeout) else { return [] }
            return ArchiveSearchProvider.parse(data, format: .wordpressJSON, source: source).filter { Self.isStory($0.title, lead: lead) }.map { Self.pending($0, lead: lead) }
        }
        let volumes: [SitemapVolume] = switch source {
        case .protv: ProTVArchiveService.sitemapVolumes(for: period, now: now)
        case .digi24: SitemapVolume.months(from: DateArchiveProvider.digi24FirstDay, period: period, now: now) { DateArchiveProvider.digi24SitemapURL(for: $0) }
        case .kanald: ArchivePlanner.kanalDVolumes(for: period, now: now)
        case .observator: await observatorArchive(now: now) ?? []
        default: []
        }
        func held(by volume: SitemapVolume, in all: [AuthorDiscovery.Lead]) -> [AuthorDiscovery.Lead] { all.filter { $0.day >= volume.first && $0.day <= volume.last } }
        // The file that has the most of them.
        guard let volume = volumes.max(by: { held(by: $0, in: leads).count < held(by: $1, in: leads).count }), !held(by: volume, in: leads).isEmpty else {
            discovery.leads = []
            return []
        }
        let wanted = held(by: volume, in: leads)
        discovery.leads.removeAll(where: wanted.contains)
        var found: [Article] = []
        for url in volume.urls where !Task.isCancelled {
            guard let entries = try? await sitemaps.read(url, closedSince: volume.closedSince(now: now), now: now, where: { entry in
                wanted.contains { Self.isStory(entry, lead: $0) }
            }) else { continue }
            for article in SitemapMatcher.articles(from: entries, volume: volume, source: source) {
                guard let lead = wanted.first(where: { Self.isStory(SitemapParser.title(fromSlug: article.url), lead: $0) || Self.isStory(article.title, lead: $0) }) else { continue }
                found.append(Self.pending(article, lead: lead))
            }
        }
        return found
    }

    /// Agerpres has neither files nor pages of its journalists: the day is looked up in its sections.
    private func agerpres(_ leads: [AuthorDiscovery.Lead], on day: CalendarDay, sections: inout [String: Int], now: Date) async -> [Article] {
        var missing = leads, found: [Article] = []
        // Most of someone's stories are in one or two of them.
        let order = ArchivePlanner.agerpresWholeSections.enumerated().sorted { (-(sections[$0.element] ?? 0), $0.offset) < (-(sections[$1.element] ?? 0), $1.offset) }.map(\.element)
        for section in ArchivePlanner.agerpresSections(order, words: [], isWhole: true) where !missing.isEmpty && !Task.isCancelled {
            guard case .listing(let listing) = section.kind else { continue }
            var route = section, position = ArchiveCursor.Position()
            route.before = day.nextStart
            route.since = day.start
            for _ in 0..<Self.agerpresPages where !missing.isEmpty && !position.isDone && !Task.isCancelled {
                guard case .success(let reading) = await readListing(listing, route: route, source: .agerpres, period: .customRange(from: day, to: day), position: &position, now: now) else { break }
                for article in reading.articles {
                    guard let index = missing.firstIndex(where: { Self.isStory(article.title, lead: $0) }) else { continue }
                    found.append(Self.pending(article, lead: missing.remove(at: index)))
                    sections[section.label, default: 0] += 1
                }
            }
        }
        return found
    }

    /// Nobody is known to have signed it until its page says so.
    private static func pending(_ article: Article, lead: AuthorDiscovery.Lead) -> Article {
        var copy = article.isPlaceholderTitle ? article.headlined(lead.title, summary: article.summary, isSlugStub: false) : article
        if !copy.hasVerifiedDate { copy = copy.withVerifiedDate(DateArchiveProvider.noon(of: lead.day), precision: .day) }
        copy.pendingAuthorVerification = true
        return copy
    }

    private static func isStory(_ entry: SitemapEntry, lead: AuthorDiscovery.Lead) -> Bool {
        isStory(SitemapParser.title(fromSlug: entry.url), lead: lead) || entry.title.map { isStory($0, lead: lead) } ?? false
    }

    /// The same headline: outlets shorten it in the address, Google at its end ("…"), and an editor may
    /// have changed a word since. Three words out of four of the shorter one, and four at least.
    static func isStory(_ headline: String, lead: AuthorDiscovery.Lead) -> Bool {
        let mine = Set(SearchMatcher.terms(headline).filter { $0.count > 2 }), its = Set(SearchMatcher.terms(lead.title).filter { $0.count > 2 })
        let shorter = min(mine.count, its.count), common = mine.intersection(its).count
        return shorter >= 3 && common >= min(4, shorter) && common * 4 >= shorter * 3
    }

    // MARK: Saved author pages

    /// What the journalist's own page listed when the Wayback Machine saved it: headline, day and
    /// address of stories the live page no longer reaches. Their pages are read live like any other.
    private func savedPages(of plan: ArchivePlan, except missing: Set<Int>, source: NewsSource, year: Int, period: ArchiveDateFilter, now: Date) async -> [Article] {
        guard let recovery, year != ArchivePlanner.anyYear, source != .hotnews, !source.isWordPress else { return [] }
        let start = CalendarDay.literal(year, 1, 1), end = CalendarDay.literal(year, 12, 31)
        var lists = Set<URL>(), stories: [Article] = []
        for (index, route) in plan.routes.enumerated() where route.author != nil && !missing.contains(index) && !Task.isCancelled {
            guard case .listing(let listing) = route.kind, let page = listing.endpoints(1).first?.url, lists.insert(page).inserted, lists.count <= 2 else { continue }
            // A page lists the newest stories of the day it was saved.
            let captures = await recovery.captures(of: page, from: start, to: end.adding(days: 120), now: now)
            let copies = Self.spread(captures, over: Self.savedPages)
            let found = SavedStories()
            _ = await withTimeout(Self.patience) {
                for copy in copies where !Task.isCancelled {
                    guard let html = await recovery.page(copy, now: now) else { break }
                    await found.add(Self.savedStories(on: html, route: route, source: source).filter { Self.isWithin(period, $0) && CalendarDay(containing: $0.publishedAt).year == year })
                }
            }
            stories += await found.all
        }
        return stories
    }

    /// A few of the copies, evenly over the time they cover.
    static func spread<Value>(_ all: [Value], over count: Int) -> [Value] {
        guard all.count > count, count > 1 else { return Array(all.prefix(count)) }
        return (0..<count).map { all[$0 * (all.count - 1) / (count - 1)] }
    }

    private actor SavedStories {
        private(set) var all: [Article] = []
        func add(_ more: [Article]) { all += more }
    }
}
