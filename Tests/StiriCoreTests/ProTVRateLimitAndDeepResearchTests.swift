import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization
import Testing
@testable import StiriCore

/// stirileprotv.ro as seen by the app's own client: status codes and headers, and what was asked for.
private final class Site: Sendable {
    typealias Answer = (status: Int, headers: [String: String], body: Data)
    private let asked = Mutex<[String]>([])
    private let answer: @Sendable (String) throws -> Answer?
    let gate: SiteGate

    init(gate: SiteGate = SiteGate(protv: ProTVRequestPacer(pace: .init(burst: 1000, window: 0.01, breath: 0...0))), _ answer: @escaping @Sendable (String) throws -> Answer?) {
        self.gate = gate
        self.answer = answer
    }

    func requests(_ text: String = "") -> [String] { asked.withLock { $0.filter { text.isEmpty || $0.contains(text) } } }

    func client(isHurried: Bool = false) -> HTTPClient {
        HTTPClient(gate: gate, isHurried: isHurried) { [self] request in
            guard let url = request.url else { throw URLError(.badURL) }
            asked.withLock { $0.append(url.absoluteString) }
            let (status, headers, body) = try answer(url.absoluteString) ?? (404, [:], Data())
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/2", headerFields: headers) else { throw URLError(.badServerResponse) }
            return (body, response)
        }
    }

    var paced: PacedFetcher { PacedFetcher(client: client(), gate: gate) }

    static func ok(_ text: String = "ok") -> Answer { (200, [:], Data(text.utf8)) }
    /// What the site answers past its limit (29 Dec 2026).
    static let limit: Answer = (429, ["cf-mitigated": "challenge"], Data())
    static func isList(_ address: String) -> Bool {
        ProTVEndpointClass.classify(URL(string: address)!) == .htmlSearchAndArchive
    }
}

/// The limits of Știrile ProTV: a refusal pauses one kind of page for a moment, never the site, never
/// longer because someone asked again, and a deep search finds stories all the same.
@Suite("Știrile ProTV under its page limit")
struct ProTVRateLimitAndDeepResearchTests {
    private static let list = URL(string: "https://stirileprotv.ro/autor/adriana-stere-1-1-1/?page=2")!
    private static let story = URL(string: "https://stirileprotv.ro/stiri/actualitate/o-stire-destul-de-lunga.html")!
    private static let open: [(ProTVEndpointClass, String)] = [
        (.feedAndHomepage, "https://stirileprotv.ro/"), (.feedAndHomepage, "https://rss.stirileprotv.ro/"), (.feedAndHomepage, "https://stirileprotv.ro/ultimele-stiri/"),
        (.sitemaps, "https://stirileprotv.ro/sitemap/2025.05.xml"), (.sitemaps, "https://stirileprotv.ro/sitemap-authors.xml"),
        (.articleReader, story.absoluteString), (.articleReader, "https://stirileprotv.ro/video/play/123/"),
    ]
    private static let lists = ["https://stirileprotv.ro/cautare/?q=cutremur", "https://stirileprotv.ro/autor/sabrina-saghin/", "https://stirileprotv.ro/ultimele-stiri/?page=2", "https://stirileprotv.ro/ultimele-stiri/?page=1",
                                "https://stirileprotv.ro/stiri-despre/cutremur/", "https://stirileprotv.ro/video/arhiva/?page=3"]

    private static func pausedUntil(_ error: any Error) -> Date? {
        if case HTTPClient.HTTPError.paused(let until) = error { until } else { nil }
    }

    // MARK: Kinds of pages

    @Test("Every address of the site belongs to one kind of page; protv.md to none")
    func kinds() throws {
        for (kind, address) in Self.open { #expect(ProTVEndpointClass.classify(try #require(URL(string: address))) == kind, "\(address)") }
        for address in Self.lists { #expect(ProTVEndpointClass.classify(try #require(URL(string: address))) == .htmlSearchAndArchive, "\(address)") }
        for address in ["https://protv.md/stiri/a.html", "https://www.protv.md/", "https://www.digi24.ro/autor/x"] {
            #expect(ProTVEndpointClass.classify(try #require(URL(string: address))) == nil)
        }
    }

    @Test("A list refused with 429 or 503 blocks neither the news, nor the month files, nor a story", arguments: [429, 503])
    func isolation(_ status: Int) async throws {
        let site = Site { Site.isList($0) ? (status, [:], Data()) : Site.ok() }
        for address in Self.lists { _ = try? await site.paced.data(from: #require(URL(string: address))) }
        #expect(site.requests().count == 1)
        #expect(await site.gate.pausedUntil(.htmlSearchAndArchive) != nil)
        for kind in [ProTVEndpointClass.feedAndHomepage, .sitemaps, .articleReader] { #expect(await site.gate.pausedUntil(kind) == nil) }
        let feed = ResilientFetcher(site.client(), breaker: SourceCircuitBreaker())
        for (_, address) in Self.open {
            let url = try #require(URL(string: address))
            #expect(try await site.paced.data(from: url) == Data("ok".utf8))
            #expect(try await feed.data(from: url) == Data("ok".utf8))
        }
    }

    @Test("Even while the whole site refuses, a story the person opens is asked for")
    func openedStory() async throws {
        let isLimited = Mutex(true)
        let site = Site { _ in isLimited.withLock { $0 } ? Site.limit : Site.ok() }
        _ = try? await site.client().data(from: Self.story)
        isLimited.withLock { $0 = false }
        await #expect(throws: HTTPClient.HTTPError.self) { try await site.client().data(from: Self.story) }
        #expect(try await site.client(isHurried: true).data(from: Self.story) == Data("ok".utf8))
        // It answered: the pause is over for the others as well.
        #expect(await site.gate.pausedUntil(.articleReader) == nil)
    }

    // MARK: The pause

    @Test("15, 30, 60 and never more than 90 seconds, and only a page sent after a pause starts the next one")
    func steps() async {
        let gate = SiteGate()
        var now = Date(timeIntervalSince1970: 1_000_000)
        for pause in [15.0, 30, 60, 90, 90, 90] {
            let end = await gate.recordRefusal(Self.list, sentAt: now, now: now)
            #expect(end == now.addingTimeInterval(pause))
            // Pages already on their way, a feed that asks again, twenty impatient searches.
            for second in stride(from: 0.5, to: pause, by: 0.5) {
                let later = now.addingTimeInterval(second)
                #expect(await gate.recordRefusal(Self.list, sentAt: later, now: later) == end)
                #expect(await !gate.admits(Self.list, now: later) || second < 3)
            }
            // An answer that was sent before the pause, and refused only now, says nothing new.
            #expect(await gate.recordRefusal(Self.list, sentAt: now.addingTimeInterval(-1), now: end.addingTimeInterval(1)) <= end.addingTimeInterval(1))
            #expect(await gate.pausedUntil(.htmlSearchAndArchive, now: end) == nil)
            now = end.addingTimeInterval(1)
        }
        await gate.recordAnswer(Self.list, sentAt: now)
        #expect(await gate.recordRefusal(Self.list, sentAt: now, now: now) == now.addingTimeInterval(15))
    }

    @Test("Searches repeated during a pause send nothing and leave its end where it is")
    func fixedEnd() async throws {
        // A pause long enough for a slow machine; `steps` checks the short ones.
        let site = Site { Site.isList($0) ? (429, ["cf-mitigated": "challenge", "Retry-After": "600"], Data()) : nil }
        var ends = Set<Date>()
        for index in 0..<25 {
            do {
                _ = try await site.paced.data(from: #require(URL(string: "https://stirileprotv.ro/autor/reporter-\(index)/")))
                Issue.record("answered")
            } catch { ends.insert(try #require(Self.pausedUntil(error))) }
        }
        #expect(ends.count == 1)
        #expect(site.requests().count == 1)
        let service = ArchiveSearchService(client: site.paced, sitemaps: SitemapDiskCache(directory: nil, client: site.paced), health: SourceHealthTracker())
        for year in [2025, 2024, 2025] {
            _ = await service.harvest(SearchQuery(text: "adriana stere", mode: .author, sources: [.protv], period: .year(year)), sources: [.protv], maxPages: 3) { _ in }
        }
        #expect(site.requests().filter(Site.isList).count == 1)
        #expect(await site.gate.pausedUntil(.htmlSearchAndArchive) == ends.first)
        // Nothing is read ahead there either, until it is over.
        let rest = try #require(await site.gate.resting(as: .background)["stirileprotv.ro"]), end = try #require(ends.first)
        #expect(rest >= end)
    }

    @Test("A pause the site names is kept; without one it is ours", arguments: [("40", 40.0), ("7200", 3600), ("", 15), ("curând", 15)])
    func retryAfter(_ header: String, _ seconds: TimeInterval) async throws {
        let site = Site { _ in (429, header.isEmpty ? [:] : ["Retry-After": header], Data()) }
        do {
            _ = try await site.paced.data(from: Self.list)
        } catch {
            #expect(abs(try #require(Self.pausedUntil(error)).timeIntervalSinceNow - seconds) < 3)
        }
        #expect(HTTPClient.retryAfter(HTTPURLResponse(url: Self.list, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "Wed, 30 Dec 2026 10:00:30 GMT"])!,
                                      now: Date(timeIntervalSince1970: 1_798_624_800)) == 30)
    }

    @Test("A page that is not there, an empty one, a slow or broken answer: never a pause")
    func harmless() async throws {
        let breaker = SourceCircuitBreaker()
        let missing = Site { _ in (404, [:], Data()) }, empty = Site { _ in Site.ok("<html></html>") }, slow = Site { _ in throw URLError(.timedOut) }, broken = Site { _ in (500, [:], Data()) }
        for index in 0..<12 {
            let url = try #require(URL(string: "https://stirileprotv.ro/autor/nume-inexistent-\(index)/"))
            for site in [missing, empty, slow, broken] { _ = try? await site.paced.data(from: url) }
            _ = try? await ResilientFetcher(missing.client(), breaker: breaker).data(from: url)
        }
        for site in [missing, empty, slow, broken] {
            #expect(await site.gate.pausedUntil(.htmlSearchAndArchive) == nil)
            #expect(await !site.gate.isBlocked(Self.list))
        }
        #expect(await breaker.blockedUntil(SourceCircuitBreaker.key(Self.list)) == nil)
        #expect(missing.requests().count == 24)
        // A 404 is an answer: it also ends what a refusal began.
        await missing.gate.recordRefusal(Self.list, now: .now.addingTimeInterval(-20))
        _ = try? await missing.paced.data(from: Self.list)
        #expect(await !missing.gate.isBlocked(Self.list))
    }

    @Test("\"Reîncearcă\" asks at once, and a new refusal starts from the shortest pause")
    func manualRetry() async throws {
        let isLimited = Mutex(true)
        let site = Site(gate: SiteGate(protv: ProTVRequestPacer(pace: .init(breath: 0...0)))) { _ in isLimited.withLock { $0 } ? Site.limit : Site.ok() }
        for _ in 0..<17 { await site.gate.protv.pay() }
        for _ in 0..<3 { _ = try? await site.client(isHurried: true).data(from: Self.list) }
        #expect(await site.gate.pausedUntil(.htmlSearchAndArchive) != nil)
        await site.gate.resetCooldown(.htmlSearchAndArchive)
        #expect(await site.gate.pausedUntil(.htmlSearchAndArchive) == nil)
        #expect(await site.gate.protv.wait(as: .first) == 0)
        do {
            _ = try await ProTVRequestPacer.$urgency.withValue(.first) { try await site.paced.data(from: Self.list) }
        } catch { #expect(try #require(Self.pausedUntil(error)).timeIntervalSinceNow <= 15) }
        isLimited.withLock { $0 = false }
        await site.gate.resetArchiveCooldowns()
        #expect(try await ProTVRequestPacer.$urgency.withValue(.first) { try await site.paced.data(from: Self.list) } == Data("ok".utf8))
    }

    // MARK: Deep research

    private static func file(_ year: Int, _ month: Int, _ names: [String]) -> Site.Answer {
        Site.ok(ArchiveFixtures.urlset(names.map { ("https://stirileprotv.ro/stiri/actualitate/\($0).html", String(format: "%04d-%02d-14T10:00:00+02:00", year, month)) }))
    }

    @Test("While the lists are refused a deep search still finds stories on this Mac, in the month files and in the Wayback Machine")
    func deepResearch() async throws {
        let site = Site { address in
            if address.hasPrefix("https://web.archive.org/cdx/") {
                #expect(address.contains("inundatii"))
                return Site.ok("http://stirileprotv.ro/stiri/social/inundatii-in-moldova-in-vara-lui-2016.html 20160615101500\nhttp://protv.md/stiri/inundatii-la-chisinau.html 20160615101500\n")
            }
            if address.hasPrefix("https://web.archive.org/web/") {
                return Site.ok(#"<html><head><meta property="og:title" content="Inundatii in Moldova in vara lui 2016"><meta property="article:published_time" content="2016-06-14T09:30:00+03:00"></head><body><p>x</p></body></html>"#)
            }
            if address.contains("/sitemap/2017.01.xml") { return Self.file(2017, 1, ["inundatii-dupa-topirea-zapezii", "altceva-cu-totul"]) }
            if address.contains("/sitemap/2017.02.xml") { return Self.file(2017, 2, ["inundatii-in-delta"]) }
            // The lists are refused, and so is a story read ahead.
            return address.contains("sitemap") ? nil : Site.limit
        }
        let store = try ArticleStore(fileURL: TestFolder.root.appending(path: "deep-\(UUID().uuidString).sqlite"))
        let known = URL(string: "https://stirileprotv.ro/stiri/social/inundatii-stiute-de-acest-mac.html")!
        await store.indexMetadata([ArticleListingParser.article(url: known, title: "Inundații știute de acest Mac", summary: "", imageURL: nil,
                                                               published: CalendarDay.literal(2016, 9, 3).start.addingTimeInterval(36_000), author: nil, source: .protv, precision: .second)])
        let paced = site.paced, web = site.client()
        let service = ArchiveSearchService(client: PageCache(client: paced, directory: nil), sitemaps: SitemapDiskCache(directory: nil, client: paced), store: store,
                                           recovery: ProTVRecovery(pages: paced) { try await web.data(from: $0) }, health: SourceHealthTracker())
        let query = SearchQuery(text: "inundatii", sources: [.protv], period: .customRange(from: .literal(2016, 5, 1), to: .literal(2017, 2, 28)))
        let found = Mutex<[String: Article]>([:])
        let ledger = await service.harvest(query, sources: [.protv], maxPages: 12, deep: true) { update in
            found.withLock { found in for article in update.articles { found[article.url.lastPathComponent] = article } }
        }
        let stories = found.withLock { $0 }
        #expect(Set(stories.keys) == ["inundatii-dupa-topirea-zapezii.html", "inundatii-in-delta.html", "inundatii-stiute-de-acest-mac.html", "inundatii-in-moldova-in-vara-lui-2016.html"])
        // Dated by its own page, never by "now" or by the day it was saved.
        let saved = try #require(stories["inundatii-in-moldova-in-vara-lui-2016.html"])
        #expect(CalendarDay(containing: saved.publishedAt) == .literal(2016, 6, 14))
        // It says that the lists are missing and until when; they stay to be read.
        let status = ledger.status(.protv)
        #expect(status.state == .hasMore && status.resultCount == 4)
        let end = await site.gate.pausedUntil(.htmlSearchAndArchive)
        #expect(end != nil && status.limitedUntil == end, "\(String(describing: status.limitedUntil)) \(String(describing: end)) \(site.requests())")
        #expect(site.requests().filter(Site.isList).count == 1)
        #expect(site.requests("protv.md").isEmpty)
        #expect(ArchiveProgress.withoutLivePages(until: .now.addingTimeInterval(44)) == "Rezultate din arhiva locală & sitemap-uri Pro TV · paginarea live revine în ~45s")

        // The same search goes on with the lists once they answer.
        await site.gate.resetArchiveCooldowns()
        _ = await service.harvest(query, sources: [.protv], ledger: ledger, maxPages: 1, deep: true) { _ in }
        #expect(site.requests().filter(Site.isList).count == 2)
        #expect(site.requests("/sitemap/2017.01.xml").count == 1)
    }

    private static let topics = ArchiveFixtures.urlset(["beach-please", "beach", "please", "alegeri"].map { ("https://stirileprotv.ro/stiri-despre/\($0)/", "2026-12-01T10:00:00+02:00") })

    @Test("A deep search of a year reads the subject's list and every month, nothing else, and ends")
    func yearEnds() async throws {
        let site = Site { address in
            if address.contains("sitemap-tags") { return Site.ok(Self.topics) }
            for month in 1...12 where address.contains(String(format: "/sitemap/2023.%02d.xml", month)) {
                return Self.file(2023, month, ["beach-please-stirea-\(month)", "alta-stire-de-pe-litoral-\(month)"])
            }
            return nil
        }
        let service = ArchiveSearchService(client: site.paced, sitemaps: SitemapDiskCache(directory: nil, client: site.paced), health: SourceHealthTracker())
        let query = SearchQuery(text: "Beach, Please", sources: [.protv], period: .year(2023))
        let notes = Mutex<[String]>([])
        let ledger = await service.harvest(query, sources: [.protv], maxPages: 12, deep: true) { update in
            if let note = update.status.note { notes.withLock { $0.append(note) } }
        }
        #expect(ledger.status(.protv).state == .complete)
        #expect(ledger.status(.protv).resultCount == 12)
        // The words apart ("beach", "please") have lists too, and there is a list of all clips.
        #expect(site.requests().filter(Site.isList) == ["https://stirileprotv.ro/stiri-despre/beach-please/"])
        #expect(site.requests().count == 15)
        // The months come first: they fit in what the site gives at once.
        #expect(site.requests().filter { $0.contains("/sitemap/2023.") || Site.isList($0) }.last.map(Site.isList) == true)
        #expect(notes.withLock { $0 }.last == "arhiva ian – apr 2023, 12 din 12 luni")
    }

    @Test("Before the month files a deep search ends as well; the long lists wait until older stories are asked for")
    func longListsOnRequest() async throws {
        let site = Site { address in
            if address.contains("sitemap-tags") { return Site.ok(Self.topics) }
            return Site.isList(address) && !address.contains("stiri-despre") ? Site.ok("<html><body></body></html>") : nil
        }
        let service = ArchiveSearchService(client: site.paced, sitemaps: SitemapDiskCache(directory: nil, client: site.paced), health: SourceHealthTracker())
        let query = SearchQuery(text: "alegeri", sources: [.protv], period: .year(2014))
        var ledger = await service.harvest(query, sources: [.protv], maxPages: 12, deep: true) { _ in }
        #expect(site.requests().filter(Site.isList) == ["https://stirileprotv.ro/stiri-despre/alegeri/"])
        // It says that there is more, and does not go on by itself.
        #expect(ledger.status(.protv).state == .hasMore)
        ledger.goFurther([.protv])
        _ = await service.harvest(query, sources: [.protv], ledger: ledger, maxPages: 3, deep: true) { _ in }
        #expect(!site.requests("/ultimele-stiri/").isEmpty)
    }

    @Test("The list of reporters is refused: the search does not say that there is nothing, and finds them later")
    func refusedLists() async throws {
        let isOpen = Mutex(false)
        let site = RouteStub { address in
            if address.contains("sitemap-authors") {
                return isOpen.withLock { $0 } ? (200, Data(ArchiveFixtures.urlset([("https://stirileprotv.ro/autor/adriana-stere-1-1-1/", "2026-12-01T10:00:00+02:00")]).utf8)) : (503, Data())
            }
            return address.contains("sitemap-tags") ? (200, Data(Self.topics.utf8)) : nil
        }
        let service = ArchiveSearchService(client: site, sitemaps: SitemapDiskCache(directory: nil, client: site), health: SourceHealthTracker())
        let query = SearchQuery(text: "adriana stere", mode: .author, sources: [.protv])
        let ledger = await service.harvest(query, sources: [.protv], maxPages: 5, deep: true) { _ in }
        #expect(ledger.status(.protv).state == .hasMore)
        #expect(ledger.status(.protv).limitedUntil != nil)
        #expect(site.requests(containing: "adriana-stere-1-1-1").isEmpty)
        // The list is asked for again half a minute later.
        isOpen.withLock { $0 = true }
        let step = await service.step(source: .protv, query: query, cursor: ledger.status(.protv).cursor, deep: true, now: .now.addingTimeInterval(120))
        #expect(step.state != .failed(ArchiveSearchService.noAnswer))
        #expect(!site.requests(containing: "adriana-stere-1-1-1").isEmpty)
    }

    @Test("Whatever was typed and whichever period, no route of a subject is read without end")
    func everyRouteHasAShare() {
        let topics = ProTVArchiveService.Topics(whole: ["traian-basescu", "basescu", "elena-basescu"], partial: ["accident", "brasov"])
        for period in [ArchiveDateFilter.allTime, .year(2009), .year(2014), .year(2016), .year(2017), .year(2023), .year(2026)] {
            for topics in [topics, .init(whole: ["basescu"], isListed: false, partial: ["accident"]), .init(whole: ["basescu"], isListed: false)] {
                let plan = ArchivePlanner.plan(source: .protv, query: SearchQuery(text: "basescu", sources: [.protv], period: period), lookups: .init(topics: topics))
                let steps = plan.routes.reduce(0) { sum, route in
                    guard let share = route.allowance else { return .max / 4 }
                    // A file at a time when the site is busy.
                    if case .sitemaps(let volumes, _) = route.kind { return sum + min(share, volumes.count) }
                    return sum + share
                }
                #expect(steps <= ArchiveSearchService.mostSteps, "\(period) \(plan.routes.map(\.label))")
            }
        }
    }

    @Test("A reporter's page that is refused: the saved copy of it answers")
    func savedAuthorPage() async throws {
        let archive = SimulatedProTV()
        let page = "<html><body><h1>Adriana Stere</h1>" + (0..<10).map { archive.card($0) }.joined() + "</body></html>"
        let site = Site { address in
            if address.hasPrefix("https://web.archive.org/web/") { return address.contains("/autor/adriana-stere-1-1-1/") ? Site.ok(page) : nil }
            if address.contains("sitemap-authors") { return Site.ok(ArchiveFixtures.urlset([("https://stirileprotv.ro/autor/adriana-stere-1-1-1/", "2026-12-01T10:00:00+02:00")])) }
            return Site.isList(address) ? Site.limit : nil
        }
        let paced = site.paced, web = site.client()
        let service = ArchiveSearchService(client: paced, sitemaps: SitemapDiskCache(directory: nil, client: paced),
                                           recovery: ProTVRecovery(pages: paced) { try await web.data(from: $0) }, health: SourceHealthTracker())
        let query = SearchQuery(text: "adriana stere", mode: .author, sources: [.protv])
        let found = Mutex<[Article]>([])
        let ledger = await service.harvest(query, sources: [.protv], maxPages: 3) { update in found.withLock { $0 += update.articles } }
        #expect(found.withLock { $0.count } == 10)
        #expect(found.withLock { $0.allSatisfy { $0.author == "Adriana Stere" } })
        #expect(ledger.status(.protv).limitedUntil != nil)
    }

    // MARK: Nothing is asked twice

    @Test("Ten searches for the same page at the same moment send one request")
    func coalescing() async throws {
        let started = Mutex(0)
        let site = RouteStub { _ in
            // The answer comes once all of them have asked.
            while started.withLock({ $0 }) < 10 { try? await Task.sleep(for: .milliseconds(5)) }
            try? await Task.sleep(for: .milliseconds(1500))
            return (200, Data("pagina".utf8))
        }
        let cache = PageCache(client: site, directory: nil)
        await withTaskGroup(of: Data?.self) { group in
            for _ in 0..<10 {
                group.addTask {
                    started.withLock { $0 += 1 }
                    return try? await cache.data(from: Self.list)
                }
            }
            for await data in group { #expect(data == Data("pagina".utf8)) }
        }
        #expect(site.requestCount == 1)
    }

    @Test("2025, 2024 and 2025 again: the second time nothing is asked for, and an old copy stands in during a pause")
    func pagesAreKept() async throws {
        let folder = TestFolder.root.appending(path: "pages-\(UUID().uuidString)")
        let archive = SimulatedProTV()
        let site = Site { address in
            guard address.contains("/autor/adriana-stere-1-1-1/") else {
                return Site.ok(ArchiveFixtures.urlset([("https://stirileprotv.ro/autor/adriana-stere-1-1-1/", "2026-12-01T10:00:00+02:00"), ("https://stirileprotv.ro/stiri-despre/cutremur/", "2026-12-01T10:00:00+02:00")]))
            }
            // 48 stories a page, 300 pages of the site's list apart: three years on eleven pages.
            let number = address.firstRange(of: "?page=").flatMap { Int(address[$0.upperBound...]) } ?? 1
            guard number <= 11 else { return nil }
            let cards = (0..<48).map { archive.card(((number - 1) * 48 + $0) * 300) }.joined()
            return Site.ok("<html><body><h1>Adriana Stere</h1>\(cards)<div class=\"pagination\"><a href=\"https://stirileprotv.ro/autor/adriana-stere-1-1-1/?page=11\">11</a></div></body></html>")
        }
        func search(_ year: Int, videoOnly: Bool = false) async -> Int {
            // A new reader every time: what is kept is on the disk, not in memory.
            let cache = PageCache(client: site.paced, directory: folder)
            let service = ArchiveSearchService(client: cache, sitemaps: SitemapDiskCache(directory: folder.appending(path: "maps"), client: site.paced), health: SourceHealthTracker())
            var query = SearchQuery(text: "adriana stere", mode: .author, sources: [.protv], period: .year(year))
            query.videoOnly = videoOnly
            return await service.harvest(query, sources: [.protv], maxPages: 2) { _ in }.status(.protv).resultCount
        }
        let first = await search(2025), other = await search(2024)
        #expect(first > 0 && other > 0, "\(first) \(other) \(site.requests())")
        let asked = site.requests().count
        #expect(await search(2025) == first)
        #expect(await search(2024) == other)
        #expect(await search(2025, videoOnly: true) == first)
        #expect(site.requests().count == asked)
        #expect(Set(site.requests("/autor/")).count == site.requests("/autor/").count)

        // Tomorrow the copies are old: the site is asked, and while it refuses they still answer.
        await site.gate.recordRefusal(Self.list, retryAfter: 600)
        let cache = PageCache(client: site.paced, directory: folder), client = site.paced
        let page = try await cache.page(#require(URL(string: "https://stirileprotv.ro/autor/adriana-stere-1-1-1/")), isForced: false, now: .now.addingTimeInterval(24 * 3600)) {
            try await client.get(Self.list, validators: nil, policy: .standard)
        }
        guard case .data(let data, _) = page else { Issue.record("no copy"); return }
        #expect(String(decoding: data, as: UTF8.self).contains("Adriana Stere"))
        #expect(site.requests().count == asked)
        await cache.removeAll()
        #expect(await cache.usedBytes() == 0)
    }

    @Test("A reporter's address is learnt once, numbers and all, and so is that a name has none")
    func authorDirectory() async throws {
        let archive = SimulatedProTV()
        let site = Site { address in
            if address.contains("sitemap-authors") {
                return Site.ok(ArchiveFixtures.urlset([("https://stirileprotv.ro/autor/adriana-stere-1-1-1/", "2026-12-01T10:00:00+02:00"), ("https://stirileprotv.ro/autor/sabrina-saghin/", "2026-12-01T10:00:00+02:00")]))
            }
            return address.contains("/autor/adriana-stere-1-1-1/") ? Site.ok("<h1>Adriana Stere</h1>" + archive.card(1)) : nil
        }
        let store = try ArticleStore(fileURL: TestFolder.root.appending(path: "authors-\(UUID().uuidString).sqlite"))
        func search(_ name: String) async -> SourceHarvestStatus {
            let service = ArchiveSearchService(client: site.paced, sitemaps: SitemapDiskCache(directory: nil, client: site.paced), store: store, health: SourceHealthTracker())
            return await service.harvest(SearchQuery(text: name, mode: .author, sources: [.protv]), sources: [.protv], maxPages: 1) { _ in }.status(.protv)
        }
        #expect(await search("Adriana Stere").resultCount == 1)
        #expect(await search("stere adriana").resultCount == 1)
        #expect(site.requests("sitemap-authors").count == 1)
        #expect(Set(site.requests("/autor/")) == ["https://stirileprotv.ro/autor/adriana-stere-1-1-1/"])
        #expect(await store.authorPages(named: "Săghin Sabrina", of: .protv).slugs == ["sabrina-saghin"])

        _ = await search("Ion Inexistent")
        let guesses = site.requests("inexistent").filter { $0.contains("/autor/") }.count
        #expect((1...3).contains(guesses))
        #expect(await store.authorPages(named: "ion inexistent", of: .protv).isMissing)
        _ = await search("Ion Inexistent")
        #expect(site.requests("inexistent").filter { $0.contains("/autor/") }.count == guesses)
        // Two weeks later it is worth another look.
        #expect(await !store.authorPages(named: "ion inexistent", of: .protv, now: .now.addingTimeInterval(15 * 24 * 3600)).isMissing)
        #expect(await site.gate.pausedUntil(.htmlSearchAndArchive) == nil)
    }

    @Test("Where a year begins in a reporter's list is found with a few pages, however unevenly they wrote", arguments: [2023, 2024, 2025])
    func fewProbes(_ year: Int) async {
        // 77 pages since November 2020, most of them from the last two years.
        let first = CalendarDay.literal(2020, 11, 1).start, last = CalendarDay.literal(2026, 12, 29).start
        @Sendable func date(_ page: Double) -> Date { last.addingTimeInterval(-last.timeIntervalSince(first) * pow(page / 77, 1.8)) }
        let end = CalendarDay.literal(year + 1, 1, 1).start
        let found = await ArchivePageSeeker.seek(before: end, begins: first) { page in
            page > 77 ? .beyondEnd : .span(.init(newest: date(Double(page - 1)), oldest: date(Double(page)), lastPage: 77))
        }
        #expect(found.reachesPeriod && found.probes <= 6)
        #expect(date(Double(found.page - 1)) >= end && date(Double(found.page + 2)) < end)
    }

    @Test("Ten searches in a row stay under what the site answers")
    func budget() async {
        // Measured from one address: 20 to 25 pages within a minute were too many, 17 in every 62 s were not.
        let purse = ProTVRequestPacer(pace: .init())
        var now = Date(timeIntervalSince1970: 1_000_000), sent: [Date] = []
        while sent.count < 120 {
            now += await purse.wait(as: .search, now: now)
            await purse.pay(now: now)
            sent.append(now)
        }
        func most(in window: TimeInterval) -> Int { sent.indices.map { start in sent[start...].prefix { $0 < sent[start] + window }.count }.max() ?? 0 }
        #expect(most(in: 60) <= 16)
        #expect(most(in: 300) <= 80)
    }
}
