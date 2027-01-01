import Foundation
import Testing
@testable import StiriCore

@Suite("All-time search by author and period")
struct AllTimeAuthorArchiveTests {
    static let now = RomanianDateParser.parse("2026-12-24T12:00:00+02:00")!.date

    static func article(_ slug: String, _ source: NewsSource = .protv, author: String? = nil, at date: Date = now, precision: DatePrecision = .second) -> Article {
        let url = URL(string: "https://stirileprotv.ro/stiri/actualitate/\(slug).html")!
        return Article(id: URLCanonicalizer.canonical(url), source: source, title: "Bugetul pe anul viitor, \(slug)", summary: "", url: url, imageURL: nil,
                       publishedAt: date, category: .actualitate, rawCategory: nil, isNoise: false, author: author, datePrecision: precision)
    }

    // MARK: Names

    @Test("Author slugs: diacritics folded, both name orders", arguments: [
        ("Rareș Năstase", "rares-nastase", "nastase-rares"), ("NĂSTASE Rareș", "nastase-rares", "rares-nastase"),
        ("ștefan țăranu", "stefan-taranu", "taranu-stefan"),
    ])
    func slugs(_ name: String, _ first: String, _ second: String) {
        #expect(AuthorQueryResolver.slugs(name) == [first, second])
    }

    @Test("A name of three words, a surname alone, and the outlet's own list")
    func slugLists() {
        let slugs = AuthorQueryResolver.slugs("Popescu Andrei Luca")
        #expect(slugs.first == "popescu-andrei-luca")
        #expect(slugs.contains("andrei-luca-popescu"))
        #expect(AuthorQueryResolver.slugs("Saghin").isEmpty)
        let known = ["sabrina-saghin", "silviu-paraschiv", "ana-tudoran"]
        #expect(AuthorQueryResolver.slugs(in: known, matching: "Săghin") == ["sabrina-saghin"])
        #expect(AuthorQueryResolver.slugs(in: known, matching: "Paraschiv Silviu") == ["silviu-paraschiv"])
        #expect(AuthorQueryResolver.slugs(in: known, matching: "Ion Pop").isEmpty)
    }

    @Test("Bylines match in any order; a verified author page signs its stories")
    func attribution() {
        #expect(AuthorQueryResolver.matches("Rareș Năstase", query: "nastase rares"))
        #expect(AuthorQueryResolver.matches("Paula Herlo, Cosmin Savu", query: "cosmin savu"))
        #expect(!AuthorQueryResolver.matches("Paula Pop, Cosmin Savu", query: "Paula Savu"))
        #expect(!AuthorQueryResolver.matches(nil, query: "Paula Herlo"))
        let signed = AuthorQueryResolver.attribute([Self.article("a"), Self.article("b", author: "Redacția Știrile ProTV"), Self.article("c", author: "Cosmin Savu")], to: "Paula Herlo")
        #expect(signed.map(\.author) == ["Paula Herlo", "Paula Herlo", "Paula Herlo, Cosmin Savu"])
    }

    // MARK: Periods

    static func range(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> ArchiveDateFilter {
        .customRange(from: .literal(a.0, a.1, a.2), to: .literal(b.0, b.1, b.2))
    }

    @Test("Typed periods")
    func typedPeriods() {
        let cases: [(String, ArchiveDateFilter?)] = [
            ("mai 2022", Self.range((2022, 5, 1), (2022, 5, 31))), ("Februarie 2024", Self.range((2024, 2, 1), (2024, 2, 29))),
            ("februarie 2023", Self.range((2023, 2, 1), (2023, 2, 28))), ("14.08.2023", Self.range((2023, 8, 14), (2023, 8, 14))),
            ("14 august 2023", Self.range((2023, 8, 14), (2023, 8, 14))), ("2021", .year(2021)), ("29.02.2024", Self.range((2024, 2, 29), (2024, 2, 29))),
            ("mai 2022 – iulie 2022", Self.range((2022, 5, 1), (2022, 7, 31))), ("mai – iulie 2022", Self.range((2022, 5, 1), (2022, 7, 31))),
            ("1.03.2021 - 15.03.2021", Self.range((2021, 3, 1), (2021, 3, 15))), ("de la 1.03.2021 până la 15.03.2021", Self.range((2021, 3, 1), (2021, 3, 15))),
            ("ieri", Self.range((2026, 12, 23), (2026, 12, 23))), ("29.02.2023", nil), ("ceva", nil), ("", nil),
        ]
        for (text, expected) in cases { #expect(ArchiveDateFilter.parse(text, now: Self.now) == expected, "\(text)") }
    }

    @Test("Whole Bucharest days, with daylight saving and leap years")
    func bounds() {
        let day = Self.range((2024, 2, 29), (2024, 2, 29))
        #expect(day.isSingleDay)
        #expect(day.contains(RomanianDateParser.parse("2024-02-29T00:00:00+02:00")!.date))
        #expect(day.contains(RomanianDateParser.parse("2024-02-29T23:59:59+02:00")!.date))
        #expect(!day.contains(RomanianDateParser.parse("2024-03-01T00:00:00+02:00")!.date))
        // The day the clocks go forward has 23 hours.
        let short = Self.range((2024, 3, 31), (2024, 3, 31))
        #expect(short.end!.timeIntervalSince(short.start!) == 23 * 3600)
        let year = ArchiveDateFilter.year(2020)
        #expect(year.contains(RomanianDateParser.parse("2020-12-31T23:59:59+02:00")!.date))
        #expect(!year.contains(RomanianDateParser.parse("2021-01-01T00:00:00+02:00")!.date))
        #expect(ArchiveDateFilter.allTime.contains(.distantPast))
        #expect(year.isPast(now: Self.now) && !ArchiveDateFilter.year(2026).isPast(now: Self.now) && !ArchiveDateFilter.allTime.isPast(now: Self.now))
        #expect(ArchiveDateFilter.recentYears(now: Self.now) == [2026, 2025, 2024, 2023, 2022])
        #expect(ArchiveDateFilter.olderYears(now: Self.now).first == 2021 && ArchiveDateFilter.olderYears(now: Self.now).contains(2015))
        // Reversed ends are read the right way round.
        #expect(Self.range((2022, 5, 3), (2022, 5, 1)).firstDay == .literal(2022, 5, 1))
    }

    @Test("WordPress outlets are asked for the period itself")
    func serverSidePeriod() throws {
        let url = try #require(ArchiveSearchProvider.endpoints(for: .hotnews, query: "buget", page: 1, period: .year(2019)).first)
        #expect(url.isDateFiltered)
        #expect(url.url.absoluteString.contains("after=2018-12-31") && url.url.absoluteString.contains("before=2020-01-01"))
    }

    // MARK: Finding a period in a listing

    /// A listing of `pages` pages, one per `step` days back from now, the way outlets answer.
    actor Listing {
        let pages: Int, step: Double, tellsLast: Bool
        private(set) var asked: [Int] = []
        init(pages: Int, step: Double, tellsLast: Bool) { (self.pages, self.step, self.tellsLast) = (pages, step, tellsLast) }

        nonisolated func date(_ page: Double) -> Date { AllTimeAuthorArchiveTests.now.addingTimeInterval(-page * step * 86_400) }
        func probe(_ page: Int) -> ArchivePageSeeker.Probe {
            asked.append(page)
            guard page <= pages else { return .beyondEnd }
            return .span(.init(newest: date(Double(page) - 1), oldest: date(Double(page)), lastPage: tellsLast ? pages : nil))
        }
    }

    @Test("50 pages: the first page of any year in at most 10 requests, never past it", arguments: [true, false], [2025, 2023, 2021, 2018])
    func seeking(_ tellsLast: Bool, _ year: Int) async {
        let listing = Listing(pages: 50, step: 60, tellsLast: tellsLast)
        let end = ArchiveDateFilter.year(year).end!
        let result = await ArchivePageSeeker.seek(before: end, estimate: nil) { await listing.probe($0) }
        let first = (1...50).first { listing.date(Double($0)) < end }!
        #expect(result.reachesPeriod)
        #expect(result.probes <= 10)
        #expect(await listing.asked.count == result.probes)
        #expect(result.page <= first && first - result.page <= 3, "page \(result.page), first \(first)")
    }

    @Test("5,000 pages, an outlet whose archive ends too early, and one that fails")
    func seekingLimits() async {
        let long = Listing(pages: 5000, step: 0.9, tellsLast: true)
        let end = ArchiveDateFilter.year(2018).end!
        let found = await ArchivePageSeeker.seek(before: end, estimate: nil) { await long.probe($0) }
        #expect(found.probes <= 10 && found.reachesPeriod && long.date(Double(found.page)) > end.addingTimeInterval(-86_400 * 3))

        let recent = Listing(pages: 12, step: 5, tellsLast: false)
        let missing = await ArchivePageSeeker.seek(before: end, estimate: nil) { await recent.probe($0) }
        #expect(!missing.reachesPeriod && missing.probes <= 10)

        let broken = await ArchivePageSeeker.seek(before: end, estimate: nil) { _ in .failed }
        #expect(broken.probes == 1)
    }

    // MARK: Cursors

    /// An author page of the kind ProTV serves: cards with exact times, and links to other pages.
    static func authorPage(_ slug: String, name: String, page: Int, last: Int, firstDay: CalendarDay) -> String {
        let cards = (0..<48).map { index in
            let day = firstDay.adding(days: -((page - 1) * 48 + index))
            return """
            <article class="article-card"><a href="https://stirileprotv.ro/stiri/actualitate/stirea-numarul-\((page - 1) * 48 + index)-a-jurnalistului.html">
            <h2>Știrea numărul \((page - 1) * 48 + index) a jurnalistului</h2>\(index == 0 ? "<svg class=\"video-icon\"></svg>" : "")
            <time datetime="\(day.iso)T10:00:00+02:00">\(day.iso)</time></a></article>
            """
        }.joined()
        return "<html><body><h1>\(name)</h1>\(cards)<ul class=\"pagination\"><a href=\"/autor/\(slug)/?page=2\">2</a><a href=\"/autor/\(slug)/?page=\(last)\">\(last)</a></ul></body></html>"
    }

    static func protv(pages: Int) -> PagedStub {
        let stub = PagedStub()
        for page in 1...pages {
            stub.set(ProTVArchiveService.authorURL(slug: "sabrina-saghin", page: page)!.absoluteString,
                     authorPage("sabrina-saghin", name: "Sabrina Saghin", page: page, last: pages, firstDay: .literal(2026, 12, 20)))
        }
        return stub
    }

    @Test("\"Încarcă articole mai vechi\" goes on from the next page, without repeats, until the end")
    func cursors() async throws {
        let stub = Self.protv(pages: 5)
        let service = ArchiveSearchService(client: stub, health: SourceHealthTracker())
        // Reversed name order.
        let query = SearchQuery(text: "saghin sabrina", mode: .author)
        let found = Collector()
        // The listed stories end in December 2026: in any later year that year comes first, and is empty.
        var ledger = await service.harvest(query, sources: [.protv], maxPages: 2, now: Self.now) { await found.add($0) }
        #expect(await found.articles.count == 96)
        #expect(ledger.status(.protv).state == .hasMore)
        ledger = await service.harvest(query, sources: [.protv], ledger: ledger, maxPages: 10, deep: true, now: Self.now) { await found.add($0) }
        let articles = await found.articles
        #expect(articles.count == 240)
        #expect(Set(articles.map(\.id)).count == 240)
        #expect(articles.allSatisfy { $0.author == "Sabrina Saghin" && $0.hasVerifiedDate })
        #expect(ledger.status(.protv).state == .complete)
    }

    @Test("A year goes straight to its pages and keeps only its days")
    func periodOnAuthorPage() async throws {
        let stub = Self.protv(pages: 50)
        let service = ArchiveSearchService(client: stub, health: SourceHealthTracker())
        let query = SearchQuery(text: "Sabrina Saghin", mode: .author, period: .year(2023))
        let found = Collector()
        _ = await service.harvest(query, sources: [.protv], maxPages: 12) { await found.add($0) }
        let articles = await found.articles
        #expect(articles.count == 365)
        #expect(articles.allSatisfy { CalendarDay(containing: $0.publishedAt).year == 2023 })
        // The seek and the year's nine pages, not the 22 pages before them.
        #expect(stub.requestCount <= 24)
    }

    @Test("An unknown journalist is an empty answer; a site that refuses is a failure")
    func missingAuthor() async {
        let service = ArchiveSearchService(client: PagedStub(), health: SourceHealthTracker())
        let step = await service.step(source: .protv, query: SearchQuery(text: "Nimeni Altcineva", mode: .author), cursor: ArchiveCursor())
        #expect(step.articles == [])
        let refusing = PagedStub()
        refusing.set("https://www.digi24.ro/cautare?q=buget", status: 429, "")
        let failed = await ArchiveSearchService(client: refusing, health: SourceHealthTracker())
            .step(source: .digi24, query: SearchQuery(text: "buget"), cursor: ArchiveCursor())
        #expect(failed.articles == nil && failed.state.isFailed)
    }

    // MARK: What is shown

    @Test("The same story twice: the richer facts win, whichever came first")
    func merging() {
        let poor = Self.article("a", precision: .unknown)
        var rich = Self.article("a", author: "Paula Herlo", at: ArchiveDateFilter.year(2021).start!)
        rich.hasVideo = true
        rich.videoDuration = 165
        for merged in [poor.merged(with: rich), rich.merged(with: poor)] {
            #expect(merged.author == "Paula Herlo" && merged.hasVideo == true && merged.videoDuration == 165)
            #expect(merged.hasVerifiedDate && merged.publishedAt == rich.publishedAt)
        }
    }

    @Test("No invented dates: undated stories wait outside a period, and are marked unknown without one")
    func undated() {
        let undated = Self.article("fara-data", precision: .unknown), old = Self.article("veche", at: ArchiveDateFilter.year(2021).start!)
        var query = SearchQuery(text: "bugetul", period: .year(2026))
        var results = ArchiveResults.build([undated, old], local: [], query: query)
        #expect(results.articles.isEmpty && results.undecided.map(\.id) == [undated.id])
        query.period = .allTime
        results = ArchiveResults.build([undated, old], local: [], query: query)
        #expect(results.articles.count == 2)
        #expect(results.articles.first { $0.id == undated.id }?.hasVerifiedDate == false)
        // The span above the list only counts dates that are known.
        #expect(results.spanText == "Ian 2021")
    }

    @Test("Counts per outlet, video share and span of the list")
    func summary() {
        var a = Self.article("a", at: RomanianDateParser.parse("2020-04-10T10:00:00+03:00")!.date)
        a.hasVideo = true
        let b = Self.article("b", at: Self.now), c = Self.article("c", .digi24, at: Self.now)
        let all = ArchiveResults.build([a, b, c], local: [], query: SearchQuery(text: "bugetul", sort: .oldest))
        #expect(all.articles.first?.id == a.id)
        #expect(all.summary == "3 articole · 1 video · Apr 2020 – Dec 2026")
        let one = ArchiveResults.build([a, b, c], local: [], query: SearchQuery(text: "bugetul", sources: [.digi24]))
        #expect(one.articles.map(\.id) == [c.id] && one.counts == [.protv: 2, .digi24: 1] && one.totalAcrossSources == 3)
        // Author searches: another journalist's story is out, one signed by the desk waits for its page.
        let desk = Self.article("d", author: "Redacția Știrile ProTV"), other = Self.article("e", author: "Cosmin Savu")
        let author = ArchiveResults.build([desk, other], local: [], query: SearchQuery(text: "Paula Herlo", mode: .author))
        #expect(author.articles.isEmpty && author.undecided.map(\.id) == [desk.id])
    }

    @Test("The progress line")
    func progress() {
        var status = SourceHarvestStatus()
        status.state = .loading
        status.note = "pagina 4"
        let line = ArchiveProgress.line([.protv: status], order: NewsSource.builtIn, isDeep: true, results: ArchiveResults())
        #expect(line == "Cercetare profundă Știrile ProTV · pagina 4 · 0 știri")
    }
}
