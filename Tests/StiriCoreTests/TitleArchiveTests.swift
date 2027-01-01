import Foundation
import Synchronization
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StiriCore

@Suite("Title archive")
struct TitleArchiveTests {
    /// Answers with `body` and counts the addresses asked for.
    final class Site: HTTPFetching {
        let asked = Mutex<[String]>([])
        let body: @Sendable (String) throws -> String
        /// How often Știrile ProTV still answers "not now" when asked for its turn.
        let busy = Mutex(0)
        init(_ body: @escaping @Sendable (String) throws -> String) { self.body = body }
        func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
            asked.withLock { $0.append(url.absoluteString) }
            return .data(Data(try body(url.absoluteString).utf8), HTTPValidators(etag: nil, lastModified: nil))
        }
        func prefix(_ url: URL, maxBytes: Int) async throws -> Data { Data() }
        func expectedWait(for url: URL) async -> TimeInterval {
            guard url.host() == "stirileprotv.ro" else { return 0 }
            return busy.withLock { left in
                left -= 1
                return left >= 0 ? 200 : 0
            }
        }
    }

    static func archive(client: any HTTPFetching = Site { _ in throw HTTPClient.HTTPError.status(500) },
                        wayback: @escaping @Sendable (URL) async throws -> Data = { _ in Data() }) throws -> TitleArchive {
        try TitleArchive(fileURL: FileManager.default.temporaryDirectory.appending(path: "titles-\(UUID().uuidString)/t.sqlite"), client: client, wayback: wayback)
    }

    static func story(_ path: String, title: String? = nil, day: CalendarDay = .literal(2012, 5, 3), precision: DatePrecision = .day) -> TitleArchive.Story {
        .init(url: URL(string: "https://stirileprotv.ro\(path)")!, title: title, published: day.start, precision: precision)
    }

    @Test("Finds words of the headline or address, in any order and without diacritics, by outlet and period")
    func search() async throws {
        let archive = try Self.archive()
        await archive.add([Self.story("/stiri/actualitate/cutremur-puternic-in-vrancea.html", title: "Cutremur puternic în Vrancea"),
                           Self.story("/stiri/actualitate/inundatii-grave-la-galati.html", day: .literal(2015, 1, 1))], source: .protv)
        #expect(await archive.search(SearchQuery(text: "vrancea cutrem")).map(\.title) == ["Cutremur puternic în Vrancea"])
        #expect(await archive.search(SearchQuery(text: "inundații")).map(\.title) == ["Inundatii grave la galati"])
        #expect(await archive.search(SearchQuery(text: "cutremur galati")).isEmpty)
        #expect(await archive.search(SearchQuery(text: "cutremur", sources: [.digi24])).isEmpty)
        #expect(await archive.search(SearchQuery(text: "cutremur", period: .year(2012))).count == 1)
        #expect(await archive.search(SearchQuery(text: "cutremur", period: .year(2013))).isEmpty)
        #expect(await archive.search(SearchQuery(text: "cu\"tremur OR *")).isEmpty)
    }

    @Test("A story is kept once; a real headline and a surer date replace what the address gave")
    func upgrade() async throws {
        let archive = try Self.archive()
        await archive.add([Self.story("/stiri/social/pisica-salvata-de-pompieri.html", day: .literal(2020, 1, 1), precision: .unknown)], source: .protv)
        #expect(await archive.add([Self.story("/stiri/social/pisica-salvata-de-pompieri.html", title: "Pisică salvată de pompieri", precision: .minute)], source: .protv) == 0)
        let found = await archive.search(SearchQuery(text: "pisica"))
        #expect(found.map(\.title) == ["Pisică salvată de pompieri"])
        #expect(found.first?.publishedAt == CalendarDay.literal(2012, 5, 3).start)
        #expect(await archive.currentStatus().counts == [.protv: 1])
        await archive.delete()
        #expect(await archive.search(SearchQuery(text: "pisica")).isEmpty)
        #expect(await archive.currentStatus().stories == 0)
    }

    @Test("Kanal D's old dates are set aside once, and only its files are read again")
    func kanalDDates() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "titles-\(UUID().uuidString)/t.sqlite"), client = Site { _ in "" }
        let old = TitleArchive.Story(url: URL(string: "https://www.kanald.ro/o-reteta-veche-de-cozonac-18500000")!, title: nil,
                                     published: CalendarDay.literal(2022, 8, 29).start, precision: .day)
        do {
            let archive = try TitleArchive(fileURL: file, client: client)
            await archive.add([old], source: .kanald, progress: ("sitemap-kanald-2022-1", TitleArchive.finished))
            await archive.add([Self.story("/stiri/social/cozonac-de-casa-pentru-toti.html")], source: .protv, progress: ("sitemap-protv-2017-1", TitleArchive.finished))
        }
        do { try SQLiteDatabase(path: file.path(percentEncoded: false)).execute("DELETE FROM progress WHERE key = 'kanald-dates'") }
        for _ in 0..<2 {
            let archive = try TitleArchive(fileURL: file, client: client)
            let found = Dictionary(uniqueKeysWithValues: await archive.search(SearchQuery(text: "cozonac")).map { ($0.source, $0.effectiveDatePrecision) })
            #expect(found == [.kanald: .unknown, .protv: .day])
            #expect(await archive.progress("sitemap-kanald-2022-1") == nil)
            #expect(await archive.progress("sitemap-protv-2017-1") != nil)
        }
    }

    @Test("Opens the outlet's own address")
    func addresses() async throws {
        let archive = try Self.archive()
        let url = URL(string: "https://www.digi24.ro/stiri/actualitate/cutremur-mare-in-romania-385178")!
        await archive.add([.init(url: url, title: nil, published: .now, precision: .day)], source: .digi24)
        #expect(await archive.search(SearchQuery(text: "cutremur")).map(\.url) == [url])
    }

    @Test("A long file goes in a part at a time; stopped midway, it does not count as read")
    func gently() async throws {
        let archive = try Self.archive()
        let stories = (0..<2500).map { Self.story("/stiri/social/stire-cu-numarul-\($0)x.html") }
        let stopped = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await archive.addGently(stories, source: .protv, progress: ("k", TitleArchive.finished))
        }
        #expect(await stopped.value == false)
        #expect(await archive.progress("k") == nil)
        #expect(await archive.addGently(stories, source: .protv, progress: ("k", TitleArchive.finished)))
        #expect(await archive.progress("k")?.value == TitleArchive.finished)
        #expect(await archive.currentStatus().stories == 2500)
    }

    @Test("A plain ISO date is read digit by digit, exactly as the search would", arguments: [
        "2023-12-04", "2023-12-04T21:00", "2023-12-04 21:00:05", "2023-07-04T21:00:05Z", "2023-07-04T21:00:05.123Z",
        "2023-07-04T21:00:05+03:00", "2023-07-04T21:00:05-0500", "2023-02-31", "2023-13-01T10:00:00Z", "2023-12-04T25:00:00Z"
    ])
    func isoDates(text: String) {
        let plain = RomanianDateParser.plainISO8601(text), searched = RomanianDateParser.searchISO8601(text)
        #expect(plain?.date == searched?.date)
        #expect(plain?.precision == searched?.precision)
    }

    @Test("Anything else is left to the search", arguments: ["", "2023", "4 mai 2023", "2023-12-04T", "Publicat 2023-12-04T21:00", "2023-12-04T21:00 azi"])
    func otherDates(text: String) {
        #expect(RomanianDateParser.plainISO8601(text) == nil)
    }

    @Test("The headline from an address loses the number at its end, not a year", arguments: [
        ("a-declarat-epidemie-29524", "A declarat epidemie"), ("pisica-salvata--1621439", "Pisica salvata"),
        ("alegeri-in-2023", "Alegeri in 2023"), ("codul-x12345", "Codul x12345"), ("385178", "385178")
    ])
    func slug(slug: String, title: String) throws {
        #expect(SitemapParser.title(fromSlug: try #require(URL(string: "https://www.digi24.ro/stiri/\(slug)"))) == title)
    }

    @Test("Știrile ProTV is read first, and everything has its own place in the progress")
    func plan() throws {
        let jobs = TitleArchive.jobs(now: CalendarDay.literal(2026, 12, 25).start)
        let firstOther = try #require(jobs.firstIndex { $0.source != .protv })
        #expect(jobs[firstOther...].allSatisfy { $0.source != .protv })
        #expect(Set(jobs.map(\.key)).count == jobs.count)
        #expect(Set(jobs.map(\.source)) == Set(TitleArchive.sources))
    }

    @Test("A long list goes on from the page where it stopped, and ends at the page that does not exist")
    func listing() async throws {
        let site = Site { address in
            guard let page = Int(address.split(separator: "=").last ?? ""), page <= 3 else { throw HTTPClient.HTTPError.status(400) }
            return "[" + (0..<100).map { "{\"link\":\"https://hotnews.ro/stire-despre-cutremur-\(page)-\($0)\",\"title\":{\"rendered\":\"Titlul \(page) \($0)\"},\"date\":\"2016-03-01T10:00:00\"}" }.joined(separator: ",") + "]"
        }
        let archive = try Self.archive(client: site)
        let listing = ArchiveRoute.Listing(endpoints: { [.init(url: URL(string: "https://hotnews.ro/x?page=\($0)")!, format: .wordpressJSON)] }, fullPage: 100)
        let job = TitleArchive.Job(key: "k", source: .hotnews, label: "x", kind: .listing(listing, before: nil, until: nil), isLong: true, closed: .distantPast)
        let allowance = Mutex(2)
        #expect(await archive.read(job) { _ in allowance.withLock { $0 -= 1; return $0 >= 0 } } == .stopped)
        #expect(await archive.progress("k")?.value == "3")
        #expect(await archive.read(job) == .finished)
        #expect(site.asked.withLock { $0.map { $0.suffix(1) } } == ["1", "2", "3", "4"])
        #expect(await archive.isDone(job, now: .now))
        #expect(await archive.currentStatus().stories == 300)
    }

    @Test("The Wayback Machine's list: stories only, clean addresses, and the key to go on with")
    func wayback() async throws {
        let first = """
        http://www.stirileprotv.ro:80/stiri/actualitate/cutremur-in-vrancea-azi.html?utm=1 20120503101500
        http://stirileprotv.ro/stiri/actualitate/ 20120503101500
        http://stirileprotv.ro/stiri/actualitate/cutremur-in-vrancea-azi.html 20120504101500

        ro%2Cstirileprotv%29%2Fx+20120504
        """
        let page = try #require(WaybackCatalog.parse(Data(first.utf8), source: .protv))
        #expect(page.stories.map(\.url.absoluteString) == ["https://www.stirileprotv.ro/stiri/actualitate/cutremur-in-vrancea-azi.html"])
        #expect(page.stories.first?.precision == .unknown)
        #expect(page.resumeKey == "ro%2Cstirileprotv%29%2Fx+20120504")
        #expect(WaybackCatalog.parse(Data("<html>503</html>".utf8), source: .protv) == nil)

        let archive = try Self.archive { url in
            Data((url.absoluteString.contains("resumeKey=") ? "http://stirileprotv.ro/stiri/social/a-doua-pagina-citita.html 20120601000000\n" : first).utf8)
        }
        let job = TitleArchive.Job(key: "w", source: .protv, label: "w", kind: .wayback(year: 2012), isLong: true, closed: .distantPast)
        #expect(await archive.read(job) == .finished)
        #expect(await archive.currentStatus().stories == 2)
    }

    @Test("A refusal leaves the site alone and keeps nothing as read")
    func refusal() async throws {
        let site = Site { _ in throw HTTPClient.HTTPError.browserCheck }
        let archive = try Self.archive(client: site) { _ in throw URLError(.timedOut) }
        await archive.build(rounds: 1) { _ in true }
        let status = await archive.currentStatus()
        #expect(status.done == 0)
        // One question per outlet, not one per list.
        #expect(site.asked.withLock { $0.count } == 6)
    }

    @Test("While Știrile ProTV wants no more pages, the lists of the others are read; then it comes first again")
    func turns() async throws {
        let site = Site { _ in throw HTTPClient.HTTPError.status(404) }
        site.busy.withLock { $0 = 3 }
        let archive = try Self.archive(client: site)
        // Ended before Kanal D's files, which follow ten seconds apart.
        await archive.build(rounds: 1) { isLong in !isLong && site.asked.withLock { $0.count } < 150 }
        let hosts = site.asked.withLock { $0.map { $0.split(separator: "/")[1] } }
        #expect(hosts.prefix(3).allSatisfy { $0 == "www.digi24.ro" })
        let first = try #require(hosts.firstIndex(of: "stirileprotv.ro")), last = try #require(hosts.lastIndex(of: "stirileprotv.ro"))
        #expect(first == 3 && hosts[first...last].allSatisfy { $0 == "stirileprotv.ro" })
        #expect(await archive.currentStatus().current == nil)
    }

    @Test("A long list stops at a page whose turn is far away and keeps its place")
    func waiting() async throws {
        let site = Site { _ in "[]" }
        site.busy.withLock { $0 = 1 }
        let archive = try Self.archive(client: site)
        let listing = ArchiveRoute.Listing(endpoints: { [.init(url: URL(string: "https://stirileprotv.ro/x?page=\($0)")!, format: .wordpressJSON)] }, fullPage: 100)
        let job = TitleArchive.Job(key: "k", source: .protv, label: "x", kind: .listing(listing, before: nil, until: nil), isLong: true, closed: .distantPast)
        #expect(await archive.read(job) == .waiting)
        #expect(await archive.progress("k")?.value == "1" && site.asked.withLock { $0.isEmpty })
    }

    @Test("A section is read from the page where its older part begins, and a missing file is no refusal")
    func seeking() async throws {
        // Ten pages, one per year from 2026 back.
        let site = Site { address in
            guard let page = Int(address.split(separator: "=").last ?? ""), page <= 10 else { throw HTTPClient.HTTPError.status(404) }
            return "[" + (0..<100).map { "{\"link\":\"https://hotnews.ro/stire-despre-cutremur-\(page)-\($0)\",\"title\":{\"rendered\":\"Titlul \(page) \($0)\"},\"date\":\"\(2027 - page)-03-01T10:00:00\"}" }.joined(separator: ",") + "]"
        }
        let archive = try Self.archive(client: site)
        let listing = ArchiveRoute.Listing(endpoints: { [.init(url: URL(string: "https://hotnews.ro/x?page=\($0)")!, format: .wordpressJSON)] }, fullPage: 100, estimate: { _, _ in 9 })
        let job = TitleArchive.Job(key: "k", source: .hotnews, label: "x", kind: .listing(listing, before: CalendarDay.literal(2021, 1, 1).start, until: nil), isLong: true, closed: .distantPast)
        #expect(await archive.read(job) == .finished)
        for year in 2017...2020 { #expect(await archive.search(SearchQuery(text: "cutremur", period: .year(year))).count == 100) }

        let volume = SitemapVolume(urls: [URL(string: "https://hotnews.ro/x?page=99")!], first: .literal(2012, 6, 1), last: .literal(2012, 6, 30))
        #expect(await archive.read(.init(key: "s", source: .hotnews, label: "x", kind: .sitemaps(volume), isLong: false, closed: .distantPast)) == .finished)
    }

    @Test("Fast offline ProTV plan uses monthly sitemaps (2017–present) and Wayback CDX (2008–2016), skipping Ultimele știri")
    func protvFastOfflinePlan() {
        let now = CalendarDay.literal(2026, 12, 25).start
        let fast = TitleArchive.protvFastOfflineJobs(now: now)
        let fullKeys = Set(TitleArchive.jobs(now: now).map(\.key))

        #expect(fast.allSatisfy { $0.source == .protv })
        #expect(fast.allSatisfy { !$0.isLong })
        #expect(Set(fast.map(\.key)).count == fast.count)
        #expect(Set(fast.map(\.key)).isSubset(of: fullKeys))

        // No Ultimele știri listing job.
        #expect(!fast.contains { if case .listing = $0.kind { true } else { false } })

        // Monthly sitemaps from 2017–2026 (10 years * 12 months = 120) and Wayback for 2008–2016 (9 years).
        let sitemapCount = fast.count { if case .sitemaps = $0.kind { true } else { false } }
        let waybackYears = fast.compactMap { job -> Int? in
            if case .wayback(let year) = job.kind { return year }
            return nil
        }
        #expect(sitemapCount == 120)
        #expect(waybackYears == Array(2008...2016))
    }

    @Test("Fast offline ProTV build gathers sitemaps + Wayback, interleaves while ProTV paces, and resumes without repeating closed lists")
    func protvFastOfflineBuild() async throws {
        let now = CalendarDay.literal(2017, 2, 15).start
        let waybackAsked = Mutex<[String]>([])
        let site = Site { address in
            if address.contains("2017.01.xml") {
                return """
                <?xml version="1.0" encoding="UTF-8"?>
                <urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
                    <url><loc>https://stirileprotv.ro/stiri/actualitate/zapada-mare-in-ianuarie-2017.html</loc><lastmod>2017-01-12T10:00:00+02:00</lastmod></url>
                </urlset>
                """
            }
            if address.contains("2017.02.xml") {
                return """
                <?xml version="1.0" encoding="UTF-8"?>
                <urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
                    <url><loc>https://stirileprotv.ro/stiri/actualitate/proteste-mari-in-februarie-2017.html</loc><lastmod>2017-02-05T18:00:00+02:00</lastmod></url>
                </urlset>
                """
            }
            throw HTTPClient.HTTPError.status(404)
        }
        // First two pacer checks make ProTV wait, so Wayback CDX runs immediately while ProTV rests.
        site.busy.withLock { $0 = 1 }

        let archive = try Self.archive(client: site) { url in
            waybackAsked.withLock { $0.append(url.absoluteString) }
            if url.absoluteString.contains("from=2010") {
                return Data("http://stirileprotv.ro/stiri/social/inundatii-puternice-in-vara-2010.html 20100701120000\n".utf8)
            }
            return Data()
        }

        await archive.buildProTVOfflineArchive(now: now)

        let askedSite = site.asked.withLock { $0 }
        let askedWayback = waybackAsked.withLock { $0 }
        #expect(askedSite.count == 2)
        #expect(!askedSite.contains { $0.contains("ultimele-stiri") })
        #expect(askedWayback.count == 9)

        #expect(await archive.search(SearchQuery(text: "zapada ianuarie")).count == 1)
        #expect(await archive.search(SearchQuery(text: "proteste februarie")).count == 1)
        #expect(await archive.search(SearchQuery(text: "inundatii 2010")).count == 1)
        #expect(await archive.currentStatus().counts == [.protv: 3])

        // Running again skips all completed lists without making new requests.
        await archive.buildProTVOfflineArchive(now: now)
        #expect(site.asked.withLock { $0.count } == 2)
        #expect(waybackAsked.withLock { $0.count } == 9)
    }

    @Test("Any keyword in 2008–2016 finds Știrile ProTV stories via Wayback Machine CDX without crawling Ultimele știri")
    func protvWaybackKeywordSearch2008_2016() async throws {
        let site = Site { _ in throw HTTPClient.HTTPError.status(404) }
        let cdxAsked = Mutex<[String]>([])
        let recovery = ProTVRecovery(pages: site) { url in
            cdxAsked.withLock { $0.append(url.absoluteString) }
            return Data("""
            http://stirileprotv.ro/stiri/social/reteta-cozonac-traditional-din-vrancea.html 20120415103000
            http://stirileprotv.ro/stiri/social/reteta-cozonac-simplu-de-casa.html 20120416120000
            """.utf8)
        }
        let service = ArchiveSearchService(client: site, recovery: recovery)
        let query = SearchQuery(text: "cozonac vrancea", period: .year(2012))
        let step = await service.step(source: .protv, query: query, cursor: ArchiveCursor(), now: CalendarDay.literal(2026, 12, 25).start)

        let articles = try #require(step.articles)
        #expect(articles.map(\.url.absoluteString) == ["https://stirileprotv.ro/stiri/social/reteta-cozonac-traditional-din-vrancea.html"])
        #expect(step.note == "Wayback Machine 2012")
        #expect(cdxAsked.withLock { $0.count } == 1)
        #expect(cdxAsked.withLock { $0.first?.contains("from=20120101&to=20121231") } == true)
        #expect(!site.asked.withLock { $0.contains { $0.contains("ultimele-stiri") } })
    }
}
