import Foundation
import Synchronization
import Testing
@testable import StiriCore

extension SiteGate {
    /// One without a pace, for tests about something else.
    static func roomy() -> SiteGate {
        SiteGate(protv: ProTVRequestPacer(pace: .init(burst: 1000, window: 0.01, concurrent: 100, breath: 0...0)))
    }
}

/// How fast an archive is read: what a site allows, waits that are said out loud, and "busy, later".
@Suite("The pace of an archive")
struct ArchivePaceTests {
    static let page = URL(string: "https://stirileprotv.ro/ultimele-stiri/?page=10118")!

    /// A gate without the breath between two pages; the lists of stirileprotv.ro rest when asked for.
    static func gate(resting: Bool = false, burst: Int = 15, window: TimeInterval = 62) async -> SiteGate {
        let gate = SiteGate(protv: ProTVRequestPacer(pace: .init(burst: burst, window: window, breath: 0...0)))
        if resting { await gate.recordRefusal(page, retryAfter: 600) }
        return gate
    }

    @Test("Fifteen pages, then the next when the first is a minute old: asking and waiting never make the wait longer")
    func minute() async {
        let pacer = ProTVRequestPacer(pace: .init(burst: 15, window: 60)), start = Date(timeIntervalSince1970: 1_000_000)
        #expect(await pacer.wait(as: .search, now: start) == 0)
        for second in 0..<15 { await pacer.pay(now: start.addingTimeInterval(Double(second))) }
        let now = start.addingTimeInterval(15)
        #expect(await pacer.balance(now: now) == 0)
        // Whoever leaves more to the others waits for more pages to be a minute old; a search begins at
        // once, the feed never waits, and the cards on screen come before the rest of the search.
        let waits: [(ProTVRequestPacer.Urgency, TimeInterval)] = [(.now, 0), (.first, 0), (.visible, 46), (.search, 48), (.months, 50), (.further, 53), (.background, 55)]
        for (urgency, wait) in waits { #expect(await pacer.wait(as: urgency, now: now) == wait, "\(urgency)") }
        // However often it is asked, the page comes back at the same moment.
        for second in 1...46 { #expect(await pacer.wait(as: .visible, now: now.addingTimeInterval(Double(second))) == Double(46 - second)) }
        // What never waits counts as well, and everything is free again a minute after the last page.
        for _ in 0..<4 { await pacer.pay(now: now) }
        #expect(await pacer.balance(now: now) == -4)
        #expect(await pacer.rest(as: .background, now: now) == 60)
        #expect(await pacer.balance(now: now.addingTimeInterval(60)) == 15)
        #expect(await pacer.wait(as: .background, now: now.addingTimeInterval(60)) == 0)
    }

    @Test("After a refusal a single page leaves, whatever was left before")
    func afterRefusal() async {
        let gate = await Self.gate()
        await gate.recordRefusal(Self.page)
        #expect(await gate.protv.balance() == ProTVRequestPacer.afterRefusal)
        #expect(await gate.protv.wait(as: .first) == 0)
        #expect(await gate.protv.wait(as: .visible) > 60)
        await gate.networkChanged()
        #expect(await gate.protv.balance() == 15)
    }

    @Test("\"Busy, later\" is asked once more where that helps; anything else is taken as it is", arguments: [(429, 2), (503, 2), (404, 1), (403, 1)])
    func retry(_ status: Int, _ asked: Int) async throws {
        let count = Mutex(0)
        let site = RouteStub { _ in count.withLock { $0 += 1; return $0 } == 1 ? (status, Data()) : (200, Data("ok".utf8)) }
        let paced = PacedFetcher(client: site, gate: SiteGate(), retryAfter: 0.01)
        let answer = try? await paced.data(from: #require(URL(string: "https://www.digi24.ro/arhiva?p=2")))
        #expect(site.requestCount == asked)
        #expect((answer != nil) == (asked == 2))
    }

    @Test("stirileprotv.ro is never asked again right after a refusal", arguments: [429, 503])
    func noRetry(_ status: Int) async {
        let site = RouteStub { _ in (status, Data()) }
        let paced = PacedFetcher(client: site, gate: await Self.gate(), retryAfter: 0.01)
        for _ in 0..<5 {
            await #expect { try await paced.data(from: Self.page) } throws: { error in
                guard case HTTPClient.HTTPError.paused(let until) = error else { return false }
                return (10...15.1).contains(until.timeIntervalSinceNow)
            }
        }
        #expect(site.requestCount == 1)
    }

    @Test("Waiting for its turn does not use up a page's own time")
    func waitIsNotSlowness() async throws {
        let gate = await Self.gate(burst: 1, window: 0.6)
        await gate.protv.pay()
        let paced = PacedFetcher(client: RouteStub { _ in (200, Data("ok".utf8)) }, gate: gate, urgency: .search)
        #expect(try await paced.data(from: Self.page, within: .milliseconds(300)) == Data("ok".utf8))
        // A slow site still does.
        let slow = PacedFetcher(client: RouteStub { _ in try? await Task.sleep(for: .seconds(20)); return (200, Data()) }, gate: await Self.gate())
        await #expect(throws: URLError.self) { try await slow.data(from: Self.page, within: .milliseconds(50)) }
    }

    @Test("Readings that only complete a page do not wait at all")
    func impatience() async {
        let gate = await Self.gate()
        for _ in 0..<14 { await gate.protv.pay() }
        let paced = PacedFetcher(client: RouteStub { _ in (200, Data()) }, gate: gate)
        await #expect(throws: ProTVRequestPacer.Impatient.self) { try await paced.inTurn(Self.page, as: .visible, patience: 2) {} }
        // A new search still starts at once; its next pages come after the cards on screen.
        #expect(await ProTVRequestPacer.$urgency.withValue(.first) { await paced.expectedWait(for: Self.page) } == 0)
        #expect(await paced.expectedWait(for: Self.page) > 50)
    }

    @Test("At most two pages under way, the more pressing reader first, and whoever gives up leaves no gap")
    func turns() async throws {
        let site = RouteStub { _ in try? await Task.sleep(for: .milliseconds(30)); return (200, Data()) }
        let paced = PacedFetcher(client: site, gate: await Self.gate(burst: 40))
        await withTaskGroup(of: Void.self) { group in
            for number in 1...12 {
                group.addTask { _ = try? await paced.data(from: Self.page.appending(queryItems: [URLQueryItem(name: "n", value: "\(number)")])) }
            }
            let givingUp = Task { try await paced.data(from: Self.page) }
            givingUp.cancel()
            await #expect(throws: (any Error).self) { try await givingUp.value }
        }
        #expect(site.requestCount == 12)
        #expect(site.peak <= 2)
    }

    @Test("A site whose lists rest: search and day say so, and until when")
    func refused() async {
        let gate = await Self.gate(resting: true)
        let said = await gate.refusal(for: Self.page)
        #expect(said == "pauză scurtă cerută de site, revine în ~10 min")
        #expect(await gate.refusal(for: URL(string: "https://www.digi24.ro/a")!) == nil)
        let site = RouteStub { _ in (429, Data()) }
        let paced = PacedFetcher(client: site, gate: gate)
        // Everything the site has is refused, and nothing else knows the period: no list is asked for.
        let service = ArchiveSearchService(client: paced, sitemaps: SitemapDiskCache(directory: nil, client: paced), health: SourceHealthTracker())
        let query = SearchQuery(text: "klaus iohannis", sources: [.protv], period: .year(2022))
        let ledger = await service.harvest(query, sources: [.protv], maxPages: 3, deep: true) { _ in }
        #expect(ledger.status(.protv).limitedUntil != nil)
        #expect(site.requests(containing: "stiri-despre").isEmpty && site.requests(containing: "ultimele-stiri").isEmpty)
        let day = await DateArchiveService(client: paced).articles(on: CalendarDay.literal(2012, 5, 14), sources: [.protv])
        guard case .refused(let reason, _) = day.statuses[.protv] else { Issue.record("\(String(describing: day.statuses[.protv]))"); return }
        #expect(reason.contains("pauză scurtă cerută de site"))
        await gate.recordAnswer(Self.page)
        #expect(await gate.refusal(for: Self.page) == nil)
    }

    @Test("A surname finds the site's most used topic first, and all of them are read quickly")
    func mostUsedTopicFirst() {
        // In the order of the site's own list.
        let listed = ["traian-basescu", "cutremur", "basescu", "ioana-basescu", "mircea-basescu", "elena-basescu"]
        let topics = ProTVArchiveService.topics(in: listed, words: ["basescu"])
        #expect(topics.whole == ["traian-basescu", "basescu", "ioana-basescu"])
        let plan = ArchivePlanner.plan(source: .protv, query: SearchQuery(text: "basescu", sources: [.protv], period: .year(2009)),
                                       lookups: .init(topics: topics))
        let quick = plan.routes.filter { !$0.isDeep && $0.label == "subiect" }
        #expect(quick.count == 3)
    }

    @Test("A topic named after the year searched comes first, one named after another year not at all")
    func topicOfTheYear() {
        let listed = ["alegeri-anticipate", "alegeri", "alegeri-2024", "alegeri-prezidentiale", "alegeri-2014"], now = CalendarDay.literal(2026, 12, 29).start
        func whole(_ period: ArchiveDateFilter) -> [String] {
            ProTVArchiveService.topics(in: listed, words: ["alegeri"], years: ArchiveSearchService.years(of: period, now: now)).whole
        }
        #expect(ArchiveSearchService.years(of: .year(2014), now: now) == 2014...2014)
        #expect(whole(.year(2014)) == ["alegeri-2014", "alegeri-anticipate", "alegeri"])
        #expect(whole(.year(2018)) == ["alegeri-anticipate", "alegeri", "alegeri-prezidentiale"])
        #expect(whole(.allTime) == ["alegeri-anticipate", "alegeri", "alegeri-2024"])
    }

    @Test("A list of Știrile ProTV is not read page by page for bylines alone")
    func noPageForABylineAlone() throws {
        let url = try #require(URL(string: "https://stirileprotv.ro/stiri/actualitate/o-stire.html"))
        let image = URL(string: "https://static4.libertatea.ro/foto.jpg")
        func story(_ source: NewsSource, _ url: URL, precision: DatePrecision = .minute) -> Article {
            Article(id: url.absoluteString, source: source, title: "O știre întreagă", summary: "", url: url, imageURL: image,
                    publishedAt: Date(timeIntervalSince1970: 1_790_000_000), category: .actualitate, rawCategory: nil, isNoise: false,
                    datePrecision: precision)
        }
        #expect(!ArticleHydrator.listNeedsPage(story(.protv, url)))
        #expect(ArticleHydrator.listNeedsPage(story(.protv, url, precision: .unknown)))
        let other = try #require(URL(string: "https://www.digi24.ro/stiri/o-stire-1"))
        #expect(ArticleHydrator.listNeedsPage(story(.digi24, other)))
    }

    @Test("While the lists rest a search gives what the month files hold, says until when, and ends",
          arguments: [("klaus iohannis", false), ("klaus iohannis", true), ("buget", true)])
    func search(_ words: String, _ deep: Bool) async throws {
        let map = Data(ArchiveFixtures.urlset([("https://stirileprotv.ro/stiri/politic/klaus-iohannis-despre-buget.html", "2022-05-14T10:00:00+03:00")]).utf8)
        let site = RouteStub { $0.contains("/sitemap/2022.") ? (200, map) : nil }
        let service = ArchiveSearchService(client: PacedFetcher(client: site, gate: await Self.gate(resting: true)), sitemaps: SitemapDiskCache(directory: nil, client: site),
                                           perSourceTimeout: .milliseconds(200), health: SourceHealthTracker())
        let query = SearchQuery(text: words, sources: [.protv], period: .year(2022))
        let found = Mutex(Set<String>())
        let ledger = await service.harvest(query, sources: [.protv], maxPages: 6, deep: deep) { update in
            found.withLock { $0.formUnion(update.articles.map(\.url.lastPathComponent)) }
        }
        #expect(found.withLock { $0 } == ["klaus-iohannis-despre-buget.html"])
        #expect(ledger.status(.protv).state == .hasMore)
        #expect(ledger.status(.protv).limitedUntil.map { (500...600).contains($0.timeIntervalSinceNow) } == true)
        #expect(site.requests(containing: "stiri-despre").isEmpty && site.requests(containing: "ultimele-stiri").isEmpty)
    }
}

extension ArchivePaceTests {
    @Test("A reporter's name among all fields reads their own page, not years of clip headlines")
    func reporterName() {
        let lookups = ArchivePlanner.Lookups(knownSlugs: ["cosmin-stan"], topics: .init(whole: ["cosmin-stan"]))
        let plan = ArchivePlanner.plan(source: .protv, query: SearchQuery(text: "cosmin stan", sources: [.protv], period: .year(2020)), lookups: lookups)
        #expect(plan.routes.first?.label == "pagina autorului")
        #expect(plan.routes.first?.isDeep == false)
        #expect(!plan.routes.contains { $0.label.hasPrefix("arhiva video") })
    }

    @Test("A reporter whose page address ends in numbers is still recognised", arguments: ["adriana stere", "stere adriana"])
    func numberedAddress(_ name: String) async throws {
        let list = Data(ArchiveFixtures.urlset([("https://stirileprotv.ro/autor/adriana-stere-1-1-1/", "2026-12-01T10:00:00+02:00")]).utf8)
        let site = RouteStub { $0.contains("sitemap-authors") ? (200, list) : nil }
        let service = ArchiveSearchService(client: site, sitemaps: SitemapDiskCache(directory: nil, client: site), health: SourceHealthTracker())
        let plan = try #require(await service.plan(source: .protv, query: SearchQuery(text: name, sources: [.protv], period: .year(2025)), hints: ArchiveHints(), now: .now))
        #expect(plan.routes.first?.label == "pagina autorului")
        #expect(!plan.routes.contains { $0.label.hasPrefix("arhiva video") })
    }
}
