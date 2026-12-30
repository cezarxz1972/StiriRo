import Foundation
import Synchronization
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StiriCore

/// A journalist's stories of 2020–2023. Two fixes before this one were tested without what broke them:
/// a page of theirs too long to walk through, years it leaves out, and outlets without such a page.
@Suite("Author search in 2020–2023")
struct HistoricalAuthorSearch2020_2023Tests {
    typealias Pages = AllTimeAuthorArchiveTests

    // MARK: Finding a year on a long author page

    /// 80 pages of 48 stories, `perDay` a day, newest first: back to 2016.
    static func span(_ page: Int, perDay: Int = 1, of last: Int = 80) -> ArchivePageSeeker.Probe {
        guard (1...last).contains(page) else { return .beyondEnd }
        let newest = CalendarDay.literal(2026, 12, 20).start, day = 86_400.0
        return .span(.init(newest: newest.addingTimeInterval(-Double((page - 1) * 48 / perDay) * day),
                           oldest: newest.addingTimeInterval(-Double((page * 48 - 1) / perDay) * day), lastPage: last))
    }

    @Test("Every year of an 80-page author archive is found within 10 requests, though page 1 is far too new", arguments: [2020, 2021, 2022, 2023])
    func eightyPages(year: Int) async throws {
        let end = try #require(ArchiveDateFilter.year(year).end), asked = Mutex<[Int]>([])
        let found = await ArchivePageSeeker.seek(before: end) { page in
            asked.withLock { $0.append(page) }
            return Self.span(page)
        }
        let pages = asked.withLock { $0 }
        #expect(pages.first == 1 && pages.count > 1 && pages.count <= 10)
        #expect(found.probes == pages.count && found.reachesPeriod)
        // The first page that has a story of the year, or one just before it: never one after.
        let first = try #require((1...80).first { if case .span(let span) = Self.span($0) { span.oldest < end } else { false } })
        #expect((max(1, first - 2)...first).contains(found.page))
    }

    @Test("Pages read for one year serve the next one")
    func seeded() async throws {
        let read = Mutex<[Int: ArchivePageSeeker.Span]>([:])
        var probes: [Int] = []
        for year in [2023, 2022, 2021] {
            let end = try #require(ArchiveDateFilter.year(year).end)
            let result = await ArchivePageSeeker.seek(before: end, known: read.withLock { $0 }) { page in
                if case .span(let span) = Self.span(page) { read.withLock { $0[page] = span } }
                return Self.span(page)
            }
            #expect(result.reachesPeriod)
            probes.append(result.probes)
        }
        #expect(probes[1] <= 4 && probes[2] <= 4)
    }

    @Test("A site that answers any page number with its last page is not an endless one")
    func repeats() async throws {
        let end = try #require(ArchiveDateFilter.year(2021).end)
        // Three pages, all newer than the period.
        let result = await ArchivePageSeeker.seek(before: end) { page in
            guard page > 3 else {
                guard case .span(var span) = Self.span(page) else { return .failed }
                span.lastPage = nil
                return .span(span)
            }
            return .repeats(page: 3)
        }
        #expect(!result.reachesPeriod && result.probes <= 5)
    }

    @Test("ProTV: each year from an 80-page author page, only its own days", arguments: [2023, 2025])
    func protvYear(year: Int) async throws {
        let stub = Pages.protv(pages: 80), found = Collector()
        let service = ArchiveSearchService(client: stub, health: SourceHealthTracker())
        _ = await service.harvest(SearchQuery(text: "Sabrina Saghin", mode: .author, period: .year(year)), sources: [.protv], maxPages: 12) { await found.add($0) }
        let articles = await found.articles
        #expect(articles.count == 365)
        #expect(articles.allSatisfy { CalendarDay(containing: $0.publishedAt).year == year && $0.author == "Sabrina Saghin" })
    }

    @Test("Several years, or any time: all of them get pages, not only the newest", arguments: [
        ArchiveDateFilter.customRange(from: .literal(2020, 1, 1), to: .literal(2023, 12, 31)), .allTime,
    ])
    func everyYear(period: ArchiveDateFilter) async throws {
        // One story a day: 80 pages reach back to 2016.
        let stub = Pages.protv(pages: 80), found = Collector()
        let service = ArchiveSearchService(client: stub, health: SourceHealthTracker())
        let ledger = await service.harvest(SearchQuery(text: "Sabrina Saghin", mode: .author, period: period), sources: [.protv], maxPages: 12, deep: true) { await found.add($0) }
        let years = Dictionary(grouping: await found.articles) { CalendarDay(containing: $0.publishedAt).year }.mapValues(\.count)
        for year in 2020...2023 { #expect(years[year, default: 0] > 0, "\(year)") }
        if period != .allTime { #expect(Set(years.keys) == [2020, 2021, 2022, 2023]) }
        #expect(ledger.status(.protv).pagesFetched <= 30)
    }

    // MARK: Years the page leaves out

    /// A page whose stories stop in 2024, the outlet's file of May 2021, and two stories in it.
    static let signed = "https://stirileprotv.ro/stiri/actualitate/ancheta-in-cazul-incendiului-de-la-spitalul-judetean-din-ploiesti.html"
    static let mentions = "https://stirileprotv.ro/stiri/social/gala-premiilor-pentru-jurnalisti-cine-a-castigat-marele-trofeu.html"

    static func short(page story: @escaping @Sendable (String) -> String? = { _ in nil }) -> RouteStub {
        let first = ProTVArchiveService.authorURL(slug: "sabrina-saghin", page: 1)!.absoluteString
        let page = Pages.authorPage("sabrina-saghin", name: "Sabrina Saghin", page: 1, last: 1, firstDay: .literal(2024, 5, 20))
        let file = ArchiveFixtures.urlset([(signed, "2021-05-14T10:53:44+03:00"), (mentions, "2021-05-20T10:53:44+03:00"),
                                           ("https://stirileprotv.ro/stiri/social/o-stire-despre-cu-totul-altceva-in-mai.html", "2021-05-21T10:53:44+03:00")])
        return RouteStub { address in
            if address == first { return (200, Data(page.utf8)) }
            if address.hasSuffix("/sitemap/2021.05.xml") { return (200, Data(file.utf8)) }
            return story(address).map { (200, Data($0.utf8)) }
        }
    }

    static func storyPage(_ title: String, author: String, date: String, body: String = "Textul știrii.") -> String {
        """
        <html><head><title>\(title)</title><meta property="og:title" content="\(title)"><script type="application/ld+json">
        {"@context":"https://schema.org","@type":"NewsArticle","headline":"\(title)","datePublished":"\(date)","author":{"@type":"Person","name":"\(author)"},"articleBody":"\(body)"}
        </script></head><body><h1>\(title)</h1><p>\(body)</p></body></html>
        """
    }

    static func google(_ items: [(title: String, site: String, day: String)]) -> Data {
        let rows = items.enumerated().map { index, item in
            """
            <item><title>\(item.title) - Sursa</title><link>https://news.google.com/rss/articles/CBMi\(index)?oc=5</link><guid isPermaLink="false">CBMi\(index)</guid>\
            <pubDate>\(item.day) 07:00:00 GMT</pubDate><description></description><source url="\(item.site)">Sursa</source></item>
            """
        }.joined()
        return Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><rss version=\"2.0\"><channel><title>x</title>\(rows)</channel></rss>".utf8)
    }

    static let hits = google([
        ("Ancheta în cazul incendiului de la Spitalul Județean din Ploiești", "https://stirileprotv.ro", "Fri, 14 May 2021"),
        ("Gala premiilor pentru jurnaliști. Cine a câștigat marele trofeu", "https://stirileprotv.ro", "Thu, 20 May 2021"),
        ("Ancheta în cazul incendiului de la Spitalul din Chișinău", "https://protv.md", "Fri, 14 May 2021"),
    ])

    @Test("The page stops in 2024: Google News is asked once, and what it names waits for its own page")
    func googleNews() async throws {
        let site = OnlineSearchTests.Site { _ in Self.hits }, found = Collector()
        let stub = Self.short { address in
            switch address {
            case Self.signed: Self.storyPage("Ancheta în cazul incendiului de la Spitalul Județean din Ploiești", author: "Sabrina Saghin", date: "2021-05-14T09:12:00+03:00")
            case Self.mentions: Self.storyPage("Gala premiilor pentru jurnaliști. Cine a câștigat marele trofeu", author: "Cosmin Savu", date: "2021-05-20T18:30:00+03:00", body: "Sabrina Saghin a fost printre invitați.")
            default: nil
            }
        }
        let service = ArchiveSearchService(client: stub, news: site.service, health: SourceHealthTracker())
        let query = SearchQuery(text: "Sabrina Saghin", mode: .author, period: .year(2021))
        let ledger = await service.harvest(query, sources: [.protv], maxPages: 12, deep: true) { await found.add($0) }
        let candidates = await found.articles
        #expect(Set(candidates.map(\.url.absoluteString)) == [Self.signed, Self.mentions])
        #expect(candidates.allSatisfy { $0.pendingAuthorVerification == true && $0.source == .protv })
        #expect(ledger.status(.protv).state == .complete)
        #expect(site.count == 1)
        let question = try #require(site.queries.first)
        #expect(question.hasPrefix("\"Sabrina Saghin\" (site:") && question.contains("site:stirileprotv.ro") && question.contains("after:2021-01-01") && !question.contains("protv.md"))
        // Neither shown nor dropped before their pages were read.
        let before = ArchiveResults.build(candidates, local: [], query: query)
        #expect(before.articles.isEmpty && before.undecided.count == 2)
        let read = HydratedLog()
        await ArticleHydrator(client: stub).hydrate(candidates, relevance: query) { await read.add($0.article) }
        let after = ArchiveResults.build(await read.items, local: [], query: query)
        #expect(after.articles.map(\.url.absoluteString) == [Self.signed] && after.undecided.isEmpty)
        #expect(after.articles.first?.author == "Sabrina Saghin")
        #expect(after.articles.first.map { ProTVLegacyPageTests.bucharest.string(from: $0.publishedAt) }?.hasPrefix("2021-05-14 09:12") == true)
        // Asked again, the answer comes from memory.
        _ = await service.harvest(query, sources: [.protv], maxPages: 12, deep: true) { _ in }
        #expect(site.count == 1)
    }

    @Test("Copies of the author's page from that year come first, and need no question to Google")
    func savedPages() async throws {
        let site = OnlineSearchTests.Site { _ in Self.hits }, found = Collector(), asked = Mutex<[String]>([])
        let stub = Self.short()
        let recovery = ProTVRecovery(pages: stub) { url in
            let address = url.absoluteString
            asked.withLock { $0.append(address) }
            if address.contains("/cdx/search/cdx?") {
                // The archive's list fails now and then: once is no reason to give up.
                if asked.withLock({ $0.count }) == 1 { throw HTTPClient.HTTPError.status(503) }
                return Data("https://stirileprotv.ro/autor/sabrina-saghin/ 20210610120000\nhttps://stirileprotv.ro/autor/sabrina-saghin/ 20211105120000\n".utf8)
            }
            let day: CalendarDay = address.contains("20210610") ? .literal(2021, 6, 9) : .literal(2021, 11, 4)
            // The heading of those years.
            return Data(Pages.authorPage("sabrina-saghin", name: "Știri scrise de Sabrina Saghin", page: address.contains("20210610") ? 1 : 2, last: 2, firstDay: day.adding(days: address.contains("20210610") ? 0 : 48)).utf8)
        }
        let service = ArchiveSearchService(client: stub, recovery: recovery, news: site.service, health: SourceHealthTracker())
        let query = SearchQuery(text: "Saghin Sabrina", mode: .author, period: .year(2021))
        _ = await service.harvest(query, sources: [.protv], maxPages: 12, deep: true) { await found.add($0) }
        let articles = await found.articles
        #expect(articles.count == 96)
        #expect(articles.allSatisfy { CalendarDay(containing: $0.publishedAt).year == 2021 && $0.author == "Sabrina Saghin" && $0.url.host() == "stirileprotv.ro" })
        #expect(ArchiveResults.build(articles, local: [], query: query).articles.count == 96)
        let list = try #require(asked.withLock { $0.first })
        #expect(list.contains("url=stirileprotv.ro/autor/sabrina-saghin") && list.contains("from=20210101") && list.contains("collapse=timestamp:6") && list.contains("limit=12"))
        #expect(site.count == 0)
    }

    @Test("Nothing anywhere: the year is empty, and the reason names the days around it")
    func honestGap() async throws {
        let stub = Self.short(), service = ArchiveSearchService(client: stub, news: OnlineSearchTests.Site { _ in Self.google([]) }.service, health: SourceHealthTracker())
        let ledger = await service.harvest(SearchQuery(text: "Sabrina Saghin", mode: .author, period: .year(2022)), sources: [.protv], maxPages: 12, deep: true) { _ in }
        let status = ledger.status(.protv)
        #expect(status.state == .complete && status.resultCount == 0)
        #expect(status.gaps.map(\.label) == ["2022"])
        #expect(ArchiveProgress.gapText(status.gaps.map { (.protv, $0) })?.contains("Știrile ProTV") == true)
        #expect(ArchiveProgress.gapText([(.protv, ArchiveGap(first: .literal(2022, 1, 1), last: .literal(2022, 12, 31), before: .literal(2021, 3, 1), after: .literal(2023, 3, 9)))])?
            .contains("trece direct de la") == true)
    }

    @Test("Agerpres has no author pages: without Google's answer it is not \"complete\"")
    func agerpres() async throws {
        let refusing = OnlineSearchTests.Site { _ in throw HTTPClient.HTTPError.status(429) }
        let query = SearchQuery(text: "Roberto Stan", mode: .author, period: .year(2020))
        let refused = await ArchiveSearchService(client: PagedStub(), news: refusing.service, health: SourceHealthTracker()).harvest(query, sources: [.agerpres], maxPages: 4, deep: true) { _ in }
        #expect(refused.status(.agerpres).state.isFailed && refusing.count <= 2)
        let empty = OnlineSearchTests.Site { _ in Self.google([]) }
        let nothing = await ArchiveSearchService(client: PagedStub(), news: empty.service, health: SourceHealthTracker()).harvest(query, sources: [.agerpres], maxPages: 4, deep: true) { _ in }
        guard case .limited(let reason) = nothing.status(.agerpres).state else { Issue.record("\(nothing.status(.agerpres).state)"); return }
        #expect(reason.contains("Agerpres"))
        // As typed, then the other way round.
        #expect(empty.queries.map { $0.prefix(14) } == ["\"Roberto Stan\"", "\"Stan Roberto\""])
    }

    // MARK: Who signed it: real pages of 2020–2023

    struct Real: Sendable, CustomTestStringConvertible {
        var file: String, source: NewsSource, url: String, author: String, published: String
        var testDescription: String { file }
    }

    static let real = [
        Real(file: "author_protv_2023.html", source: .protv, url: "https://stirileprotv.ro/stiri/actualitate/dosarul-mana-cereasca-ips-teodosie-contra-vasile-banescu-arhiepiscopia-tomisului-il-ataca-pe-purtatorul-de-cuvant.html", author: "Cristian Matei", published: "2023-12-05T19:39:00+02:00"),
        Real(file: "author_digi24_2020.html", source: .digi24, url: "https://www.digi24.ro/stiri/actualitate/codrin-stefanescu-starea-de-sanatate-a-lui-liviu-dragnea-s-a-agravat-nu-reusim-sa-luam-legatura-cu-el-1419737", author: "Ioana Coman", published: "2020-12-17T15:09:16+02:00"),
        Real(file: "author_hotnews_2021.html", source: .hotnews, url: "https://hotnews.ro/costurile-pentru-tratamentul-si-recuperarea-medicala-n-strainatate-a-pacientilor-cu-arsuri-grave-dar-si-costurile-de-transport-si-cazare-pentru-nsotitorii-lor-vor-fi-suportate-n-196447", author: "Alina Neagu", published: "2021-04-29T18:25:43+03:00"),
        Real(file: "author_observator_2020.html", source: .observator, url: "https://observatornews.ro/sanatate/bilant-coronavirus-in-romania-28-septembrie-396652.html", author: "Cornel Preda", published: "2020-09-28T12:55:00+03:00"),
        Real(file: "author_kanald_2022.html", source: .kanald, url: "https://www.kanald.ro/ce-varsta-are-micuta-emel-din-serialul-totul-pentru-familia-mea-aylin-akpinar-este-deja-o-mica-vedeta-20268041", author: "Amalia Georgescu", published: "2022-11-15T09:50:00+02:00"),
        Real(file: "author_agerpres_2020.html", source: .agerpres, url: "https://agerpres.ro/social/2020/05/15/coronavirus-gcs-14-441-de-persoane-sunt-in-carantina-alte-14-791---in-izolare-la-domiciliu--506221", author: "Roberto Stan", published: "2020-05-15"),
    ]

    @Test("Author, headline and time of publication from the page itself; another name is turned away", arguments: real)
    func realPages(page: Real) async throws {
        let html = try Fixture.data(page.file), url = try #require(URL(string: page.url))
        let stub = RouteStub { $0 == page.url ? (200, html) : nil }
        // As Google's headline leaves it: a day, nobody's name.
        let parts = page.published.prefix(10).split(separator: "-").compactMap { Int($0) }, day = CalendarDay.literal(parts[0], parts[1], parts[2])
        var candidate = ArticleListingParser.article(url: url, title: nil, summary: "", imageURL: nil, published: DateArchiveProvider.noon(of: day), author: nil, source: page.source, precision: .day)
        candidate.pendingAuthorVerification = true
        func search(_ name: String) async throws -> ArchiveResults {
            let query = SearchQuery(text: name, mode: .author, period: .year(day.year)), read = HydratedLog()
            await ArticleHydrator(client: stub).hydrate([candidate], relevance: query) { await read.add($0.article) }
            #expect(await read.count == 1)
            return ArchiveResults.build(await read.items, local: [], query: query)
        }
        let words = page.author.split(separator: " ")
        for name in [page.author, words.reversed().joined(separator: " "), page.author.uppercased()] {
            let story = try #require(try await search(name).articles.first, "\(name)")
            #expect(AuthorQueryResolver.matches(story.author, query: page.author), "\(story.author ?? "-")")
            #expect(!story.isPlaceholderTitle && story.hasVerifiedDate && story.pendingAuthorVerification == nil)
            #expect(CalendarDay(containing: story.publishedAt) == day)
            if page.published.contains("T") { #expect(abs(story.publishedAt.timeIntervalSince(try #require(RomanianDateParser.parse(page.published)).date)) < 60) }
        }
        let other = try await search("Paula Herlo")
        #expect(other.articles.isEmpty)
    }

    @Test("A credit in the text counts, also as one of several and without diacritics; being quoted does not")
    func credits() {
        let url = URL(string: Self.signed)!
        let several = Self.storyPage("Titlu", author: "Redacția Știrile ProTV", date: "2021-05-14T09:12:00+03:00", body: "Text. Reporteri: Ștefan Bălan, Ana Pop și Ion Ene.")
        for name in ["Ion Ene", "Ene Ion", "ana pop", "Stefan Balan", "Bălan Ștefan"] { #expect(SignOff.credits(name, html: several, url: url), "\(name)") }
        let quoted = Self.storyPage("Titlu", author: "Redacția Știrile ProTV", date: "2021-05-14T09:12:00+03:00", body: "Ion Ene a declarat că va demisiona.")
        #expect(!SignOff.credits("Ion Ene", html: quoted, url: url))
    }

    // MARK: Texts and questions

    @Test("What the search says while it looks")
    func progress() {
        var status = SourceHarvestStatus()
        status.state = .loading
        status.note = "pagina 15"
        let line = ArchiveProgress.author("Adriana Stere", period: .year(2021), statuses: [.protv: status], order: NewsSource.builtIn, isVerifying: true, found: 64)
        #expect(line == "Căutare autor „Adriana Stere” · 2021 · Știrile ProTV: pagina 15 · verificare arhivă & semnături… · 64 de știri")
    }

    @Test("The same headline: shortened, cut or with a word changed, never another story")
    func headlines() {
        let lead = AuthorDiscovery.Lead(title: "Ancheta în cazul incendiului de la Spitalul Județean din Ploiești", day: .literal(2021, 5, 14))
        #expect(ArchiveSearchService.isStory("ancheta in cazul incendiului de la spitalul judetean", lead: lead))
        #expect(ArchiveSearchService.isStory("Ancheta în cazul incendiului de la Spitalul din Ploiești", lead: lead))
        #expect(!ArchiveSearchService.isStory("Incendiu la Spitalul din Constanța: opt morți", lead: lead))
        #expect(!ArchiveSearchService.isStory("Ploiești", lead: lead))
    }
}
