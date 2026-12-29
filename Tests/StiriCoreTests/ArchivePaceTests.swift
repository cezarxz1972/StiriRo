import Foundation
import Synchronization
import Testing
@testable import StiriCore

/// How fast an archive is read: what a site allows, waits that are said out loud, and "busy, later".
@Suite("The pace of an archive")
struct ArchivePaceTests {
    static let page = URL(string: "https://stirileprotv.ro/ultimele-stiri/?page=10118")!

    /// A gate that has just seen `count` pages of stirileprotv.ro, `ago` seconds ago.
    static func gate(_ count: Int, ago: TimeInterval) async -> SiteGate {
        let gate = SiteGate()
        for _ in 0..<count { await gate.recordRequest(page, now: .now.addingTimeInterval(-ago)) }
        return gate
    }

    @Test("So many pages in five minutes, some of them kept for what the person waits for")
    func allowance() async {
        let gate = SiteGate(), start = Date(timeIntervalSince1970: 1_000_000)
        for second in 0..<32 { await gate.recordRequest(Self.page, now: start.addingTimeInterval(Double(second))) }
        let now = start.addingTimeInterval(60)
        // The first page leaves the window after five minutes.
        #expect(await gate.pause(for: Self.page, now: now) == 240)
        #expect(await gate.pause(for: Self.page, spare: PacedFetcher.courtesy, now: now) == 260)
        #expect(await gate.pause(for: Self.page, now: start.addingTimeInterval(300)) == 0)
        #expect(await gate.pause(for: Self.page, spare: PacedFetcher.courtesy, now: start.addingTimeInterval(300)) > 0)
        // Subdomains share it, other sites have none.
        #expect(await gate.pause(for: URL(string: "https://vremea.stirileprotv.ro/")!, now: now) == 240)
        #expect(await gate.pause(for: URL(string: "https://www.digi24.ro/a")!, now: now) == 0)
    }

    @Test("\"Busy, later\" is asked once more; anything else is taken as it is", arguments: [(429, 2), (503, 2), (404, 1), (403, 1)])
    func retry(_ status: Int, _ asked: Int) async throws {
        let count = Mutex(0)
        let site = RouteStub { _ in count.withLock { $0 += 1; return $0 } == 1 ? (status, Data()) : (200, Data("ok".utf8)) }
        let paced = PacedFetcher(client: site, gate: SiteGate(), retryAfter: 0.01)
        let answer = try? await paced.data(from: Self.page)
        #expect(site.requestCount == asked)
        #expect((answer != nil) == (asked == 2))
    }

    @Test("Waiting for its turn does not use up a page's own time")
    func waitIsNotSlowness() async throws {
        let paced = PacedFetcher(client: RouteStub { _ in (200, Data("ok".utf8)) }, gate: await Self.gate(32, ago: 299.3))
        #expect(try await paced.data(from: Self.page, within: .milliseconds(300)) == Data("ok".utf8))
        // A slow site still does.
        let slow = PacedFetcher(client: RouteStub { _ in try? await Task.sleep(for: .seconds(20)); return (200, Data()) }, gate: SiteGate())
        await #expect(throws: URLError.self) { try await slow.data(from: Self.page, within: .milliseconds(50)) }
    }

    @Test("A long wait is announced, with the time it ends")
    func announced() async {
        let end = Date.now.addingTimeInterval(200)
        let paced = PacedFetcher(client: RouteStub { _ in (200, Data()) }, gate: await Self.gate(32, ago: 100))
        let (waits, continuation) = AsyncStream.makeStream(of: Date.self)
        let reading = Task {
            await PacedFetcher.$onWait.withValue({ _, until in continuation.yield(until) }) { _ = try? await paced.data(from: Self.page) }
        }
        var iterator = waits.makeAsyncIterator()
        let until = await iterator.next()
        #expect(until.map { abs($0.timeIntervalSince(end)) < 5 } == true)
        reading.cancel()
        await reading.value
    }

    @Test("Readings that only complete a page do not wait at all")
    func impatience() async {
        let paced = PacedFetcher(client: RouteStub { _ in (200, Data()) }, gate: await Self.gate(20, ago: 10))
        await #expect(throws: PacedFetcher.Impatient.self) { try await paced.waitForTurn(Self.page, spare: PacedFetcher.courtesy, patience: 2) }
        #expect(await paced.expectedWait(for: Self.page) == 0)
    }

    @Test("A site that asked for its browser check: search and day say so, and until when")
    func refused() async {
        let gate = SiteGate()
        await gate.recordBrowserCheck(Self.page)
        let said = await gate.refusal(for: Self.page)
        #expect(said?.hasPrefix("site-ul cere o verificare în browser; NewsRo revine după ") == true)
        #expect(await gate.refusal(for: URL(string: "https://www.digi24.ro/a")!) == nil)
        let paced = PacedFetcher(client: HTTPClient(gate: gate), gate: gate)
        // The month files are refused like the pages: the reason is the site's, not a "timeout".
        let service = ArchiveSearchService(client: paced, sitemaps: SitemapDiskCache(directory: nil, client: paced), health: SourceHealthTracker())
        let query = SearchQuery(text: "klaus iohannis", sources: [.protv], period: .year(2022))
        let ledger = await service.harvest(query, sources: [.protv], maxPages: 3, deep: true) { _ in }
        #expect(ledger.status(.protv).state == .failed(said ?? ""))
        let day = await DateArchiveService(client: paced).articles(on: CalendarDay.literal(2012, 5, 14), sources: [.protv])
        #expect(day.statuses[.protv] == .refused(said ?? "", found: 0))
        #expect(day.statuses[.protv]?.isFailure == true)
        await gate.recordAnswer(Self.page)
        #expect(await gate.refusal(for: Self.page) == nil)
    }

    @Test("A long reading leaves pages of the site for the next search")
    func longReadingLeavesRoom() async throws {
        let paced = PacedFetcher(client: RouteStub { _ in (200, Data()) }, gate: await Self.gate(20, ago: 10))
        await PacedFetcher.$leftFree.withValue(PacedFetcher.keptForSearches) {
            await #expect(throws: PacedFetcher.Impatient.self) { try await paced.waitForTurn(Self.page, patience: 2) }
        }
        // A new search still starts at once.
        try await paced.waitForTurn(Self.page, patience: 2)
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

    @Test("At the page limit a search gives what needs no page and ends, instead of counting down",
          arguments: [("klaus iohannis", false), ("klaus iohannis", true), ("buget", true)])
    func search(_ words: String, _ deep: Bool) async throws {
        let map = Data(ArchiveFixtures.urlset([("https://stirileprotv.ro/stiri/politic/klaus-iohannis-despre-buget.html", "2022-05-14T10:00:00+03:00")]).utf8)
        let site = RouteStub { $0.contains("/sitemap/2022.") ? (200, map) : nil }
        let service = ArchiveSearchService(client: PacedFetcher(client: site, gate: await Self.gate(32, ago: 20)), sitemaps: SitemapDiskCache(directory: nil, client: site),
                                           perSourceTimeout: .milliseconds(200), health: SourceHealthTracker())
        let query = SearchQuery(text: words, sources: [.protv], period: .year(2022))
        let found = Mutex(Set<String>())
        // Returns at all: the site's next free page is minutes away.
        let ledger = await service.harvest(query, sources: [.protv], maxPages: 6, deep: deep) { update in
            found.withLock { $0.formUnion(update.articles.map(\.url.lastPathComponent)) }
        }
        #expect(found.withLock { $0 } == ["klaus-iohannis-despre-buget.html"])
        #expect(ledger.status(.protv).state == .hasMore)
        #expect(ledger.status(.protv).note?.hasPrefix(ArchiveProgress.pausedText) == true)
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

    @Test("A past year is not looked for while only a few pages are free: no countdown half way")
    func noCountdownWhileSeeking() async {
        let site = RouteStub { _ in (200, Data()) }
        let service = ArchiveSearchService(client: PacedFetcher(client: site, gate: await Self.gate(28, ago: 20)),
                                           sitemaps: SitemapDiskCache(directory: nil, client: site), health: SourceHealthTracker())
        let query = SearchQuery(text: "cutremur", sources: [.protv], period: .year(2013))
        let ledger = await service.harvest(query, sources: [.protv], maxPages: 6, deep: true) { _ in }
        #expect(ledger.status(.protv).note?.hasPrefix(ArchiveProgress.pausedText) == true)
        #expect(site.requests(containing: "stiri-despre").isEmpty)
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
