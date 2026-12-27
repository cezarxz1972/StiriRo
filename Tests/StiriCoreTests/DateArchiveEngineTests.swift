import Foundation
import Testing
@testable import StiriCore

/// Routes every request through a closure (page-number listings, slow endpoints) and counts
/// requests and the peak number running at once.
final class RouteStub: HTTPFetching, @unchecked Sendable {
    typealias Handler = @Sendable (String) async -> (status: Int, body: Data)?
    private let lock = NSLock()
    private let handler: Handler
    private(set) var requested: [String] = []
    private var running = 0
    private(set) var peak = 0

    init(_ handler: @escaping Handler) { self.handler = handler }

    var requestCount: Int { lock.withLock { requested.count } }
    func requests(containing text: String) -> [String] { lock.withLock { requested.filter { $0.contains(text) } } }

    func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
        lock.withLock {
            requested.append(url.absoluteString)
            running += 1
            peak = max(peak, running)
        }
        defer { lock.withLock { running -= 1 } }
        guard let (status, body) = await handler(url.absoluteString) else { throw HTTPClient.HTTPError.status(404) }
        try Task.checkCancellation()
        guard (200..<300).contains(status) else { throw HTTPClient.HTTPError.status(status) }
        return .data(body, HTTPValidators())
    }
}

/// Canned archives of all six outlets, shaped like the live answers probed in December 2026.
enum ArchiveFixtures {
    /// 13 Dec 2026, 11:00 Bucharest.
    static let now = Date(timeIntervalSince1970: 1_797_152_400)
    static let today = CalendarDay(containing: now)
    static func day(_ y: Int, _ m: Int, _ d: Int) -> CalendarDay { CalendarDay(year: y, month: m, day: d)! }

    static func urlset(_ entries: [(String, String)], extra: (String) -> String = { _ in "" }) -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?><urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">"
            + entries.map { "<url><loc>\($0.0)</loc><lastmod>\($0.1)</lastmod>\(extra($0.0))</url>" }.joined(separator: "\n")
            + "</urlset>"
    }

    // HotNews: REST window (Parse.ly authors) + per-day sitemap (UTC lastmod, one later edit).
    static let hotNewsREST = """
    [{"id":1537417,"date":"2023-12-05T14:21:00","date_gmt":"2023-12-05T12:21:00","link":"https://hotnews.ro/ciolacu-visa-waiver-1537417",
      "title":{"rendered":"Ciolacu: Mai avem un criteriu tehnic pentru Visa Waiver"},"excerpt":{"rendered":"<p>Premierul a spus…</p>"},
      "parsely":{"meta":{"author":[{"@type":"Person","name":"Viorela Marin"}],"creator":["Viorela Marin"]}}},
     {"id":1537420,"date":"2023-12-05T09:10:00","date_gmt":"2023-12-05T07:10:00","link":"https://hotnews.ro/beatrice-mahler-avertizeaza-1537420",
      "title":{"rendered":"Beatrice Mahler avertizează cu privire la gripă"},"excerpt":{"rendered":""},
      "parsely":{"meta":{"author":[{"@type":"Person","name":"Redactia Hotnews"}]}}}]
    """
    static let hotNewsDay = urlset([
        ("https://hotnews.ro/ciolacu-visa-waiver-1537417", "2023-12-05T12:21:00+00:00"),
        ("https://hotnews.ro/gaza-doi-civili-au-fost-ucisi-1537427", "2023-12-04T22:35:00+00:00"),   // 00:35 Bucharest
        ("https://hotnews.ro/uleiul-de-masline-tinta-gruparilor-1537430", "2023-12-05T16:16:38+00:00"),
        ("https://hotnews.ro/de-ce-noul-tren-electric-1537425", "2024-09-19T14:26:22+00:00"),       // edited later
    ])

    // Digi24: monthly sitemap with publication times; numbers are given when writing begins. One part of a programme.
    static let digi24Month = urlset([
        ("https://www.digi24.ro/stiri/actualitate/stire-de-luni-2600090", "2023-12-04T22:10:00+02:00"),
        ("https://www.digi24.ro/stiri/actualitate/guvernul-a-adoptat-bugetul-2600100", "2023-12-05T08:00:00+02:00"),
        ("https://www.digi24.ro/stiri/externe/summit-la-bruxelles-2600110", "2023-12-05T10:00:00+02:00"),
        ("https://www.digi24.ro/stiri/actualitate/scris-marti-aparut-joi-2600115", "2023-12-07T09:00:00+02:00"),
        ("https://www.digi24.ro/stiri/actualitate/sanatate/ministerul-sanatatii-campanie-2600120", "2023-12-05T12:00:00+02:00"),
        ("https://www.digi24.ro/stiri/actualitate/educatie/bacalaureat-2024-calendar-2600130", "2023-12-05T15:00:00+02:00"),
        ("https://www.digi24.ro/stiri/sport/fotbal-meci-2600140", "2023-12-05T21:00:00+02:00"),
        ("https://www.digi24.ro/stiri/actualitate/scris-cu-zile-inainte-2590000", "2023-12-05T11:00:00+02:00"),
        ("https://www.digi24.ro/emisiuni/pasaport-diplomatic/pasaport-diplomatic-5-decembrie-2600125", "2023-12-05T13:00:00+02:00"),
        ("https://www.digi24.ro/emisiuni-regionale/brasov/vocile-brasovului/vocile-brasovului-5-decembrie-2600126", "2023-12-05T13:05:00+02:00"),
        ("https://www.digi24.ro/stiri/actualitate/stire-de-miercuri-2600150", "2023-12-06T07:00:00+02:00"),
    ])

    static let proTVMonth = urlset([
        ("https://stirileprotv.ro/stiri/actualitate/captura-de-canabis-la-botosani.html", "2023-12-05T21:03:27+02:00"),
        ("https://stirileprotv.ro/stiri/international/alegeri-in-europa.html", "2023-12-05T08:03:27+02:00"),
        ("https://stirileprotv.ro/stiri/actualitate/alta-zi.html", "2023-12-06T08:03:27+02:00"),
    ])

    // Observator: index + three numbered files ordered by id.
    static let observatorIndex = """
    <sitemapindex><sitemap><loc>https://observatornews.ro/o_cache/sitemap/sitemap_articole_2.xml</loc></sitemap>
    <sitemap><loc>https://observatornews.ro/o_cache/sitemap/sitemap_categories.xml</loc></sitemap>
    <sitemap><loc>https://observatornews.ro/o_cache/sitemap/sitemap_articole_1.xml</loc></sitemap>
    <sitemap><loc>https://observatornews.ro/o_cache/sitemap/sitemap_articole_3.xml</loc></sitemap></sitemapindex>
    """
    static func observatorFile(start: Int, first: String) -> String {
        urlset((0..<6).map { i in ("https://observatornews.ro/social/stire-\(start + i)-\(start + i).html", first) })
    }
    static let observatorDecember = urlset([
        ("https://observatornews.ro/social/inceput-de-fisier-540000.html", "2023-11-25T10:00:00+02:00"),
        ("https://observatornews.ro/social/inceput-de-fisier-doi-540001.html", "2023-11-25T11:00:00+02:00"),
        ("https://observatornews.ro/social/inceput-trei-540002.html", "2023-11-25T12:00:00+02:00"),
        ("https://observatornews.ro/social/stire-din-4-decembrie-541990.html", "2023-12-04T20:00:00+02:00"),
        ("https://observatornews.ro/politic/guvernul-ciolacu-anunta-542000.html", "2023-12-05T07:30:00+02:00"),
        ("https://observatornews.ro/eveniment/accident-pe-a1-542010.html", "2023-12-05T09:30:00+02:00"),
        ("https://observatornews.ro/sanatate/gripa-epidemie-542015.html", "2026-02-01T09:30:00+02:00"),   // edited later
        ("https://observatornews.ro/extern/summit-ue-542020.html", "2023-12-05T13:30:00+02:00"),
        ("https://observatornews.ro/social/scoli-inchise-542030.html", "2023-12-05T17:30:00+02:00"),
        ("https://observatornews.ro/social/ultima-542040.html", "2023-12-05T22:30:00+02:00"),
        ("https://observatornews.ro/social/a-doua-zi-542050.html", "2023-12-06T07:30:00+02:00"),
    ])

    /// A story's page, with the time it appeared.
    static func page(_ published: String) -> String {
        """
        <html><head><title>Titlul de pe pagina știrii</title><script type="application/ld+json">{"@type":"NewsArticle","datePublished":"\(published)"}</script></head>
        <body><h1>Titlul de pe pagina știrii</h1></body></html>
        """
    }

    // Agerpres: digest of the day + `/politic/<page>` listing (2 pages per day, 15 per page).
    static func agerpresDigest(_ day: CalendarDay) -> String {
        let path = String(format: "/%04d/%02d/%02d/", day.year, day.month, day.day)
        return """
        <html><h1>Ştirile zilei - \(day.day) \(CalendarDay.monthNames[day.month - 1]) \(day.year)</h1>
        <a href="https://agerpres.ro/politic\(path)guvernul-a-aprobat-salariul-minim-in-constructii--1200001">Guvernul a aprobat noile valori ale salariului minim în construcţii</a>
        <a href="https://agerpres.ro/sport\(path)tenis-swiatek-si-gauff-au-castigat--1200002">Tenis: Swiatek şi Gauff au câştigat primele lor meciuri</a>
        <a href="https://agerpres.ro/economic/2026/12/13/ultima-ora-azi--1621956">Ultima oră de azi, din bara laterală</a></html>
        """
    }
    static func agerpresPolitic(page: Int) -> String {
        var links: [String] = []
        for index in 0..<15 {
            let k = (page - 1) * 15 + index
            let day = today.adding(days: -(k / 30))
            let path = String(format: "/%04d/%02d/%02d/", day.year, day.month, day.day)
            links.append("<a href=\"https://agerpres.ro/politic\(path)stire-politica-numarul-\(k)--\(3_000_000 - k)\">Știre politică numărul \(k) din arhivă</a>")
        }
        // "Ultimele știri" sidebar: today's links on every page.
        for index in 0..<4 {
            let path = String(format: "/%04d/%02d/%02d/", today.year, today.month, today.day)
            links.append("<a href=\"https://agerpres.ro/politic\(path)ultima-ora-\(index)--\(4_000_000 + index)\">Ultima oră politică numărul \(index) azi</a>")
        }
        return "<html>" + links.joined(separator: "\n") + "</html>"
    }

    static var kanalDYear: Data {
        get throws {
            let url = try #require(Bundle.module.url(forResource: "sitemap_kanald_2023.xml", withExtension: "gz", subdirectory: "Fixtures"))
            return try Data(contentsOf: url)
        }
    }

    /// Every outlet answering for 5 Dec 2023.
    static func historicalStub(kanalD: Data, slow: Set<String> = []) -> RouteStub {
        let day = Self.day(2023, 12, 5)
        let digest = DateArchiveProvider.agerpresDigestURL(number: DateArchiveProvider.agerpresEstimate(for: day))!.absoluteString
        let rest = DateArchiveProvider.hotNewsLightURL(for: day, page: 1)!.absoluteString
        let daySitemap = DateArchiveProvider.hotNewsDaySitemapURL(for: day)!.absoluteString
        return RouteStub { url in
            for prefix in slow where url.hasPrefix(prefix) { try? await Task.sleep(for: .seconds(600)) }
            func ok(_ text: String) -> (Int, Data) { (200, Data(text.utf8)) }
            switch url {
            case rest: return ok(hotNewsREST)
            case daySitemap: return ok(hotNewsDay)
            case "https://www.digi24.ro/sitemaps/sitemap-articles-2023-12.xml": return ok(digi24Month)
            case "https://stirileprotv.ro/sitemap/2023.12.xml": return ok(proTVMonth)
            case DateArchiveProvider.observatorIndex.absoluteString: return ok(observatorIndex)
            case "https://observatornews.ro/o_cache/sitemap/sitemap_articole_1.xml":
                return ok(observatorFile(start: 10_000, first: "2021-06-01T10:00:00+03:00"))
            case "https://observatornews.ro/o_cache/sitemap/sitemap_articole_2.xml": return ok(observatorDecember)
            case "https://observatornews.ro/o_cache/sitemap/sitemap_articole_3.xml":
                return ok(observatorFile(start: 560_000, first: "2024-02-01T10:00:00+02:00"))
            case "https://cdn.knd.ro/media/sitemaps/kanald.ro/sitemap_2023.xml.gz": return (200, kanalD)
            case digest: return ok(agerpresDigest(day))
            case "https://observatornews.ro/sanatate/gripa-epidemie-542015.html": return ok(page("2023-12-05T10:45:00+02:00"))
            case "https://observatornews.ro/social/a-doua-zi-542050.html": return ok(page("2023-12-06T07:30:00+02:00"))
            default:
                if url.hasPrefix("https://agerpres.ro/politic/"), let page = Int(url.dropFirst("https://agerpres.ro/politic/".count)) {
                    return ok(agerpresPolitic(page: page))
                }
                if url.hasPrefix("https://hotnews.ro/wp-json") { return (400, Data()) } // past the last page
                return nil
            }
        }
    }
}

@Suite("Date archive engine: all six outlets, any date")
struct DateArchiveEngineTests {
    typealias F = ArchiveFixtures

    @Test("5 Dec 2023: every outlet returns real articles of that Bucharest day")
    func historicalDayAllSources() async throws {
        let stub = F.historicalStub(kanalD: try F.kanalDYear)
        let service = DateArchiveService(client: stub, perSourceTimeout: .seconds(60))
        let day = F.day(2023, 12, 5)
        let result = await service.articles(on: day, now: F.now)
        for source in NewsSource.builtIn {
            guard case .found(let count) = result.statuses[source] else {
                Issue.record("\(source) → \(String(describing: result.statuses[source]))")
                continue
            }
            #expect(count > 0)
        }
        #expect(result.articles.allSatisfy { day.contains($0.publishedAt) })
        let bySource = Dictionary(grouping: result.articles, by: \.source)
        #expect(bySource[.hotnews]?.count == 5)   // 2 REST posts + 3 more from the day sitemap
        #expect(bySource[.protv]?.count == 2)
        #expect(bySource[.kanald]?.count == 3)
        // Agerpres: the digest's 2 links + the politic listing's 30 of that day (sidebar excluded).
        #expect(bySource[.agerpres]?.count == 32)
        #expect(bySource[.agerpres]?.contains { $0.url.path().contains("/2026/") } == false)
    }

    @Test("HotNews: REST titles and journalist bylines win over the day sitemap's slugs; later edits stay on their day")
    func hotNewsMerge() async throws {
        let stub = F.historicalStub(kanalD: try F.kanalDYear)
        let service = DateArchiveService(client: stub, perSourceTimeout: .seconds(60))
        let result = await service.articles(on: F.day(2023, 12, 5), sources: [.hotnews], now: F.now)
        let visa = try #require(result.articles.first { $0.url.absoluteString.hasSuffix("1537417") })
        #expect(visa.title == "Ciolacu: Mai avem un criteriu tehnic pentru Visa Waiver")
        #expect(visa.author == "Viorela Marin")
        #expect(!visa.isPlaceholderTitle)
        let edited = try #require(result.articles.first { $0.url.absoluteString.hasSuffix("1537425") })
        #expect(edited.isPlaceholderTitle)
        #expect(F.day(2023, 12, 5).contains(edited.publishedAt))
        // The lighter REST request (no 9 KB Yoast block per post).
        #expect(stub.requests(containing: "wp-json").allSatisfy { !$0.contains("yoast_head_json") && $0.contains("per_page=100") })
    }

    @Test("Digi24: its files give the time of publication, whatever the story's number; parts of programmes are left out")
    func digi24Dates() async throws {
        let stub = F.historicalStub(kanalD: try F.kanalDYear)
        let service = DateArchiveService(client: stub, perSourceTimeout: .seconds(60))
        let result = await service.articles(on: F.day(2023, 12, 5), sources: [.digi24], now: F.now)
        let ids = Set(result.articles.compactMap { DateArchiveProvider.articleID($0.url) })
        #expect(ids == [2590000, 2600100, 2600110, 2600120, 2600130, 2600140])
        #expect(result.statuses[.digi24] == .found(6))
        #expect(stub.requestCount == 1) // no page is opened to date a story
        let health = try #require(result.articles.first { DateArchiveProvider.articleID($0.url) == 2600120 })
        #expect(health.category == .sanatate)
    }

    @Test("Observator: binary search over 16 KB probes picks the file, a later edit is dated by its page")
    func observatorSearch() async throws {
        let stub = F.historicalStub(kanalD: try F.kanalDYear)
        let service = DateArchiveService(client: stub, perSourceTimeout: .seconds(60))
        let result = await service.articles(on: F.day(2023, 12, 5), sources: [.observator], now: F.now)
        let ids = Set(result.articles.compactMap { DateArchiveProvider.articleID($0.url) })
        #expect(ids == [542000, 542010, 542015, 542020, 542030, 542040])
        #expect(stub.requests(containing: "sitemap-news.php").isEmpty) // not a recent day
        let edited = try #require(result.articles.first { DateArchiveProvider.articleID($0.url) == 542015 })
        #expect(edited.effectiveDatePrecision == .second)
        #expect(edited.title == "Titlul de pe pagina știrii")
        #expect(result.statuses[.observator] == .found(6))
        // Second visit: starts and files are cached, no new probes.
        let before = stub.requests(containing: "sitemap").count
        let next = await service.articles(on: F.day(2023, 12, 6), sources: [.observator], now: F.now)
        #expect(stub.requests(containing: "sitemap").count == before)
        #expect(next.articles.compactMap { DateArchiveProvider.articleID($0.url) } == [542050])
    }

    @Test("Agerpres: interpolation search reaches a 3-year-old listing page in a handful of requests")
    func agerpresInterpolation() async throws {
        let stub = F.historicalStub(kanalD: try F.kanalDYear)
        let service = DateArchiveService(client: stub, perSourceTimeout: .seconds(60))
        let day = F.day(2023, 12, 5)
        let result = await service.articles(on: day, sources: [.agerpres], now: F.now)
        let politic = result.articles.filter { $0.url.path().hasPrefix("/politic/") && !$0.url.path().contains("salariul") }
        #expect(politic.count == 30)
        #expect(politic.allSatisfy { DateArchiveProvider.urlDay($0.url) == day })
        // ≤ 6 probes + ≤ 6 neighbours.
        #expect(stub.requests(containing: "agerpres.ro/politic/").count <= 12)
    }

    @Test("Agerpres: a list that ends, with stand-in dates of 2001 and today's stories past its end")
    func agerpresEnd() async throws {
        // Ten stories a day and thirty a page, back to 12 December 2017; then pages of 2001, then none.
        let first = CalendarDay.literal(2017, 12, 12), days = DateArchiveProvider.daysBetween(first, F.today)
        let stub = RouteStub { url in
            guard url.contains("/politic/"), let page = Int(url.split(separator: "/").last ?? "") else { return nil }
            func links(_ day: CalendarDay, _ count: Int) -> String {
                (0..<count).map { "<a href=\"/politic/\(day.year)/\(String(format: "%02d/%02d", day.month, day.day))/o-stire-politica-\(page)-\($0)--\(page * 100 + $0)\">O știre politică din arhivă, numărul \($0)</a>" }.joined()
            }
            let main = (0..<3).map { offset in
                let back = (page - 1) * 3 + offset
                return back <= days ? links(F.today.adding(days: -back), 10) : back < days + 600 ? links(CalendarDay.literal(2001, 1, 1), 10) : ""
            }.joined()
            return (200, Data((links(F.today, 5) + "<div class=\"zone-category_left_top\">" + main + "</div><div class=\"zone-category_right_top\">" + links(F.today, 5)).utf8))
        }
        let service = DateArchiveService(client: stub, perSourceTimeout: .seconds(60))
        for day in [F.day(2018, 3, 18), F.day(2017, 12, 12), F.day(2019, 5, 26)] {
            let result = await service.articles(on: day, sources: [.agerpres], now: F.now)
            #expect(result.articles.count == 10, "\(day)")
            #expect(result.statuses[.agerpres] == .found(10))
        }
        let before = await service.articles(on: F.day(2017, 11, 14), sources: [.agerpres], now: F.now)
        #expect(before.statuses[.agerpres] == .unavailable("arhiva publică începe în decembrie 2017"))
        // Three days, one section that answers: far fewer pages than going back one by one.
        #expect(stub.requests(containing: "agerpres.ro/politic/").count < 45)
    }

    @Test("Agerpres on a weekend: no digest, the section listing still answers")
    func agerpresWeekend() async throws {
        let stub = F.historicalStub(kanalD: try F.kanalDYear)
        let service = DateArchiveService(client: stub, perSourceTimeout: .seconds(60))
        let saturday = F.day(2025, 5, 17)
        let result = await service.articles(on: saturday, sources: [.agerpres], now: F.now)
        #expect(result.articles.count == 30)
        #expect(stub.requests(containing: "stirile-zilei").isEmpty)
    }

    @Test("A slow outlet times out alone and keeps what it already found (partial), others are unaffected")
    func partialTimeout() async throws {
        let day = F.day(2023, 12, 5)
        let slow = DateArchiveProvider.hotNewsDaySitemapURL(for: day)!.absoluteString
        let stub = F.historicalStub(kanalD: try F.kanalDYear, slow: [slow, "https://stirileprotv.ro/"])
        let service = DateArchiveService(client: stub, perSourceTimeout: .seconds(5), protvTimeout: .seconds(5))
        let clock = ContinuousClock()
        let start = clock.now
        let result = await service.articles(on: day, sources: [.hotnews, .protv, .digi24], now: F.now)
        // Far under the 10 minutes the slow endpoints would take. The bound is loose because the wait for a
        // free thread counts too: every suite runs at once, and small CI machines queue for half a minute.
        #expect(clock.now - start < .seconds(180))
        #expect(result.statuses[.hotnews] == .partial(2))
        #expect(result.statuses[.protv] == .failed)
        #expect(result.statuses[.digi24] == .found(6))
    }

    @Test("Progress is streamed per outlet: loading batches, then each final status")
    func streamedUpdates() async throws {
        let stub = F.historicalStub(kanalD: try F.kanalDYear)
        let service = DateArchiveService(client: stub, perSourceTimeout: .seconds(60))
        let log = UpdateLog()
        _ = await service.articles(on: F.day(2023, 12, 5), now: F.now) { update in await log.add(update) }
        let updates = await log.updates
        for source in NewsSource.builtIn {
            let own = updates.filter { $0.source == source }
            #expect(own.last.map { if case .found = $0.status { true } else { false } } == true)
        }
        #expect(updates.contains { $0.status == .loading })
    }

    @Test("Recent days read the news sitemaps first (real titles and exact times)")
    func recentNewsSitemaps() async throws {
        let yesterday = F.today.adding(days: -1)
        let stamp = String(format: "%04d-%02d-%02dT09:15:00+02:00", yesterday.year, yesterday.month, yesterday.day)
        let news = """
        <urlset xmlns:news="http://www.google.com/schemas/sitemap-news/0.9"><url>
        <loc>https://www.digi24.ro/stiri/actualitate/radu-miruta-avertizeaza-4080001</loc>
        <news:news><news:publication_date>\(stamp)</news:publication_date><news:title>Radu Miruță avertizează asupra riscurilor</news:title></news:news></url></urlset>
        """
        let stub = RouteStub { url in
            url == DateArchiveProvider.digi24NewsSitemap.absoluteString ? (200, Data(news.utf8)) : nil
        }
        let service = DateArchiveService(client: stub, perSourceTimeout: .seconds(60))
        let result = await service.articles(on: yesterday, sources: [.digi24], now: F.now)
        #expect(result.articles.first?.title == "Radu Miruță avertizează asupra riscurilor")
        #expect(result.statuses[.digi24] == .found(1))
    }

    @Test("Kanal D: past years read the yearly file, the current year every news section")
    func kanalDFiles() {
        let past = DateArchiveProvider.kanalDSitemapURLs(for: F.day(2024, 8, 19), now: F.now).map(\.lastPathComponent)
        #expect(past == ["sitemap_2024.xml.gz"])
        let current = DateArchiveProvider.kanalDSitemapURLs(for: F.day(2026, 12, 3), now: F.now).map(\.lastPathComponent)
        #expect(current.contains("sitemap_actualitate.xml.gz") && current.contains("sitemap_politica.xml.gz")
                && current.contains("sitemap_social.xml.gz"))
        #expect(!current.contains("sitemap_program.xml.gz"))
        #expect(!current.contains("news-rss.xml"))
    }

    @Test("Every 2021–2026 year resolves to real archive URLs for every outlet", arguments: [2021, 2022, 2023, 2024, 2025, 2026])
    func archiveURLsPerYear(year: Int) throws {
        let day = F.day(year, 5, 14)
        #expect(DateArchiveProvider.hotNewsLightURL(for: day, page: 1)?.query()?.contains("after=\(year)-05-13T21:00:00") == true)
        #expect(DateArchiveProvider.hotNewsDaySitemapURL(for: day)?.absoluteString == "https://hotnews.ro/sitemap.xml?yyyy=\(year)&mm=05&dd=14")
        #expect(DateArchiveProvider.digi24SitemapURL(for: day)?.lastPathComponent == "sitemap-articles-\(year)-05.xml")
        #expect(DateArchiveProvider.proTVSitemapURL(for: day)?.lastPathComponent == "\(year).05.xml")
        #expect(!DateArchiveProvider.kanalDSitemapURLs(for: day, now: F.now).isEmpty)
        #expect(DateArchiveProvider.agerpresSectionURL("politic", page: 300)?.absoluteString == "https://agerpres.ro/politic/300")
    }
}

actor UpdateLog {
    var updates: [DateArchiveUpdate] = []
    func add(_ update: DateArchiveUpdate) { updates.append(update) }
}

@Suite("Date archive building blocks")
struct DateArchiveBlocksTests {
    typealias F = ArchiveFixtures

    @Test("Article ids from every outlet's URL shape")
    func articleIDs() {
        #expect(DateArchiveProvider.articleID(URL(string: "https://www.digi24.ro/stiri/externe/macron-2633479")!) == 2633479)
        #expect(DateArchiveProvider.articleID(URL(string: "https://observatornews.ro/politic/ministrul-670311.html")!) == 670311)
        #expect(DateArchiveProvider.articleID(URL(string: "https://www.kanald.ro/casa-iubirii-20552473")!) == 20552473)
        #expect(DateArchiveProvider.articleID(URL(string: "https://agerpres.ro/economic/2026/12/13/fort-cere--1621956")!) == 1621956)
        #expect(DateArchiveProvider.articleID(URL(string: "https://stirileprotv.ro/stiri/actualitate/cfr-calatori.html")!) == nil)
    }

    @Test("Id band: the day's run, outliers left out")
    func idBand() {
        let day = [600_100, 600_110, 600_120, 600_130, 600_140]
        #expect(DateArchiveProvider.idBand(day + [1_200]) == 600_100...600_140)
        #expect(DateArchiveProvider.idBand([600_100, 600_110]) == nil)
        #expect(DateArchiveProvider.idBand(day + [9_000_000]) == 600_100...600_140)
    }

    @Test("Agerpres listing: own section links only, median day ignores the sidebar")
    func agerpresListing() {
        let items = DateArchiveProvider.agerpresListing(html: F.agerpresPolitic(page: 2209), section: "politic")
        #expect(items.count == 19)
        let median = DateArchiveProvider.medianDay(items.map(\.day))
        #expect(median == F.today.adding(days: -(2208 * 15 / 30)) || median == F.today.adding(days: -((2208 * 15 + 14) / 30)))
        let other = DateArchiveProvider.agerpresListing(html: "<a href=\"https://agerpres.ro/politic-extern/2026/12/13/x--1\">Un titlu suficient de lung aici</a>", section: "politic")
        #expect(other.isEmpty)
    }

    @Test("Interpolation estimate adapts to the observed page rate and stays in bounds")
    func interpolation() {
        let target = F.day(2023, 12, 5)
        let first = DateArchiveProvider.nextListingPage(target: target, today: F.today, observed: [], pagesPerDay: 1.4, bounds: 1...20_000)
        #expect((1500...1600).contains(first))
        // Twice as many pages a day as thought: the day is at 2,200, and the next try goes a little past it.
        let observedDay = F.today.adding(days: -(first - 1) / 2)
        let second = DateArchiveProvider.nextListingPage(target: target, today: F.today, observed: [(first, observedDay)],
                                                         pagesPerDay: 1.4, bounds: (first + 1)...20_000)
        #expect((2300...2700).contains(second))
        let secondDay = F.today.adding(days: -(second - 1) / 2)
        // With a page on each side, the third lands on it.
        let third = DateArchiveProvider.nextListingPage(target: target, today: F.today, observed: [(first, observedDay), (second, secondDay)],
                                                        pagesPerDay: 1.4, bounds: (first + 1)...(second - 1))
        #expect((2195...2225).contains(third))
        #expect(DateArchiveProvider.nextListingPage(target: target, today: F.today, observed: [], pagesPerDay: 1.4, bounds: 1...50) == 50)
    }

    @Test("Per-day sitemap: every entry belongs to the day, later edits interpolated")
    func daySitemap() {
        let day = F.day(2023, 12, 5)
        let articles = DateArchiveProvider.daySitemapArticles(from: SitemapParser.entries(Data(F.hotNewsDay.utf8)), day: day, source: .hotnews)
        #expect(articles.count == 4)
        #expect(articles.allSatisfy { day.contains($0.publishedAt) })
    }
}
