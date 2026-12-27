import Foundation
import Synchronization
import Testing
@testable import StiriCore

/// stirileprotv.ro in small: "Ultimele știri" with every story from July 2008 to December 2026, at
/// the dates measured on the real list, but longer than the app expects, so that no page is where
/// the built-in calendar says.
struct SimulatedProTV: Sendable {
    /// (page, day) as measured on 26 December 2026.
    static let measured: [(page: Double, day: CalendarDay)] = [
        (1, .literal(2026, 12, 26)), (500, .literal(2026, 6, 3)), (1000, .literal(2025, 10, 22)), (1500, .literal(2025, 3, 15)), (2000, .literal(2024, 7, 25)),
        (2500, .literal(2024, 1, 3)), (3000, .literal(2023, 5, 30)), (3500, .literal(2022, 10, 2)), (4000, .literal(2022, 1, 4)), (4500, .literal(2021, 3, 23)),
        (5000, .literal(2020, 6, 9)), (5500, .literal(2019, 8, 27)), (6000, .literal(2018, 12, 23)), (6500, .literal(2018, 4, 23)), (7000, .literal(2017, 7, 15)),
        (7500, .literal(2016, 8, 13)), (8000, .literal(2015, 9, 19)), (8500, .literal(2014, 11, 2)), (9000, .literal(2013, 12, 14)), (9500, .literal(2013, 4, 4)),
        (10_000, .literal(2012, 7, 11)), (10_500, .literal(2011, 9, 5)), (11_000, .literal(2010, 10, 27)), (11_500, .literal(2009, 12, 16)),
        (12_000, .literal(2009, 2, 12)), (12_200, .literal(2008, 10, 30)), (12_384, .literal(2008, 7, 28)),
    ]
    static let now = CalendarDay.literal(2026, 12, 27).start.addingTimeInterval(10 * 3600)
    static let sections = ["stiri/actualitate", "stiri/inspectorul-pro", "show-buzz/horoscop", "stiri/politic", ""]

    /// Pages added at the front since the measurement.
    var extra = 0
    /// Stories the list does not show.
    var hidden: @Sendable (Int) -> Bool = { _ in false }
    let perPage = 48

    var pages: Int { 12_384 + extra }
    var stories: Int { pages * perPage }

    /// Story 0 is the newest.
    func date(_ story: Int) -> Date {
        let page = Double(story) / Double(perPage) + 1 - Double(extra)
        let table = Self.measured
        guard page > 1 else { return Self.now.addingTimeInterval(-Double(story) * 60) }
        let next = table.firstIndex { $0.page >= page } ?? table.count - 1
        let (from, to) = (table[max(0, next - 1)], table[next])
        let share = to.page > from.page ? (page - from.page) / (to.page - from.page) : 0
        let newest = from.day.nextStart.addingTimeInterval(-60), oldest = to.day.nextStart.addingTimeInterval(-60)
        return newest.addingTimeInterval(oldest.timeIntervalSince(newest) * share)
    }

    func url(_ story: Int) -> String {
        let section = Self.sections[story % Self.sections.count]
        return "https://stirileprotv.ro/" + (section.isEmpty ? "" : section + "/") + "stirea-cu-numarul-\(story)-din-arhiva.html"
    }

    func title(_ story: Int) -> String { story % 7 == 0 ? "Paula Herlo, despre dosarul \(story)" : "Stirea cu numarul \(story) din arhiva" }

    func card(_ story: Int) -> String {
        """
        <article class="article-card category-card ">
        <a href="\(url(story))"><div class="article-img-wrapper"><img src="https://stirileprotv.ro/img/\(story).jpg?w=360" alt=""></div>
        \(story % 3 == 0 ? "<span class=\"video-icon\"></span>" : "")<div class="text-wrapper"><h2>\(title(story))</h2>
        <time datetime="\(date(story).ISO8601Format())" class="article-date">x</time></div></a></article>
        """
    }

    func page(_ number: Int) -> String? {
        guard (1...pages).contains(number) else { return nil }
        let cards = ((number - 1) * perPage..<number * perPage).filter { !hidden($0) }.map(card)
        let foreign = """
        <article class="article-card category-card "><a href="https://protv.md/stiri/o-stire-de-la-chisinau.html"><h2>O stire de la Chisinau</h2></a></article>
        <article class="article-card category-card "><a href="https://adevarul.ro/stiri/articol-de-la-parteneri.html"><h2>Articol de la parteneri</h2></a></article>
        <article class="article-card category-card "><a href="https://stirileprotv.ro/redirect?url=https://protv.md/a.html"><h2>Trimitere catre alt site</h2></a></article>
        """
        return "<html><body><a href=\"https://stirileprotv.ro/ultimele-stiri/?page=\(number)\"></a>" + cards.joined() + foreign
            + "<div class=\"pagination\"><a href=\"https://stirileprotv.ro/ultimele-stiri/?page=\(pages)\">\(pages)</a></div></body></html>"
    }

    /// Every story of the days, as the list has them.
    func all(from first: CalendarDay, to last: CalendarDay) -> Set<String> {
        var low = 0, high = stories
        while low < high {
            let middle = (low + high) / 2
            if date(middle) >= last.nextStart { low = middle + 1 } else { high = middle }
        }
        var found = Set<String>()
        while low < stories, date(low) >= first.start {
            if !hidden(low) { found.insert(URLCanonicalizer.canonical(URL(string: url(low))!)) }
            low += 1
        }
        return found
    }

    func client(_ others: @escaping @Sendable (String) async -> (status: Int, body: Data)? = { _ in nil }) -> RouteStub {
        RouteStub { address in
            if address.hasPrefix("https://stirileprotv.ro/ultimele-stiri/") {
                let number = address.firstRange(of: "?page=").flatMap { Int(address[$0.upperBound...]) } ?? 1
                return page(number).map { (200, Data($0.utf8)) }
            }
            return await others(address)
        }
    }
}

@Suite("Any day of Știrile ProTV")
struct ProTVArchiveEngineTests {
    static let now = SimulatedProTV.now

    static func ids(_ articles: [Article]) -> Set<String> { Set(articles.map(\.id)) }

    @Test("Every year from 2008 is read whole, within a few pages of the first guess", arguments: 2008...2026, [0, 300])
    func everyYear(_ year: Int, _ extra: Int) async throws {
        let site = SimulatedProTV(extra: extra), client = site.client(), day = CalendarDay.literal(year, year == 2008 ? 9 : 5, 14)
        let result = await ProTVArchive(client: client).fetchProTVArticles(forDateRange: day...day, now: Self.now)
        #expect(Self.ids(result.articles) == site.all(from: day, to: day))
        #expect(result.articles.count >= 20)
        #expect(result.isComplete && result.failure == nil)
        #expect(result.tiers == [.list])
        // Pages looked at besides the ones that hold the day.
        let holding = result.articles.count / site.perPage + 2
        #expect(client.requests(containing: "ultimele-stiri").count - holding <= 6)
        #expect(result.articles.allSatisfy { ProTVEcosystemRegistry.isAllowed($0.url) && $0.url.host() == "stirileprotv.ro" })
        #expect(zip(result.articles, result.articles.dropFirst()).allSatisfy { $0.publishedAt >= $1.publishedAt })
    }

    @Test("A stretch of days, and the ends of the archive")
    func stretches() async throws {
        let site = SimulatedProTV(), archive = ProTVArchive(client: site.client())
        let first = CalendarDay.literal(2014, 12, 1), last = CalendarDay.literal(2014, 12, 5)
        #expect(Self.ids(await archive.fetchProTVArticles(forDateRange: first...last, now: Self.now).articles) == site.all(from: first, to: last))
        // Before the archive begins there is nothing to ask for.
        let before = await archive.fetchProTVArticles(forDateRange: .literal(2007, 1, 1) ... .literal(2007, 1, 3), now: Self.now)
        #expect(before.articles.isEmpty && before.isComplete && before.pages == 0)
        // Its first day is on the last page.
        let start = ProTVTimeline.firstDay
        #expect(Self.ids(await archive.fetchProTVArticles(forDateRange: .literal(2008, 1, 1)...start, now: Self.now).articles) == site.all(from: start, to: start))
        let today = CalendarDay(containing: Self.now)
        #expect(Self.ids(await archive.fetchProTVArticles(forDateRange: today...today, now: Self.now).articles) == site.all(from: today, to: today))
    }

    @Test("Part of the site, words, journalist and video")
    func filters() async throws {
        let site = SimulatedProTV(), day = CalendarDay.literal(2013, 5, 14), archive = ProTVArchive(client: site.client())
        func fetch(_ subsites: Set<String> = [], query: String = "", author: String = "", videoOnly: Bool = false) async -> [Article] {
            await archive.fetchProTVArticles(forDateRange: day...day, subsites: subsites, query: query, author: author, videoOnly: videoOnly, now: Self.now).articles
        }
        let all = await fetch()
        let inspector = await fetch(["inspectorul-pro"])
        #expect(!inspector.isEmpty && inspector.count < all.count)
        #expect(inspector.allSatisfy { $0.url.path().hasPrefix("/stiri/inspectorul-pro/") && $0.subsite?.displayName == "Inspectorul PRO" })
        #expect(inspector.first?.outletLabel == "Știrile ProTV · Inspectorul PRO")
        // "Show Buzz" also means its horoscope.
        #expect(await fetch(["show-buzz"]).allSatisfy { $0.subsite?.id == "horoscop" })
        #expect(await fetch(["show-buzz"]).count == all.count { $0.url.path().contains("/horoscop/") })
        #expect(await fetch(query: "dosarul").count == all.count { $0.title.contains("dosarul") })
        #expect(await fetch(author: "Paula Herlo").count == all.count { $0.title.contains("Paula Herlo") })
        let videos = await fetch(videoOnly: true)
        #expect(!videos.isEmpty && videos.allSatisfy(\.showsVideo) && videos.count == all.count { $0.hasVideo == true })
    }

    @Test("A journalist's topic page adds the stories whose headline does not name them")
    func topic() async throws {
        let site = SimulatedProTV(), day = CalendarDay.literal(2012, 5, 14)
        let address = "https://stirileprotv.ro/stiri/social/copiii-uitati-din-spitale-un-reportaj-vechi.html"
        let client = site.client { asked in
            guard asked.contains("/stiri-despre/paula-herlo/") else { return nil }
            return (200, Data("""
                <html><body><article class="article-card category-card "><a href="\(address)"><h2>Copiii uitati din spitale</h2>
                <time datetime="2012-05-14T20:15:00+03:00">x</time></a></article></body></html>
                """.utf8))
        }
        let result = await ProTVArchive(client: client).fetchProTVArticles(forDateRange: day...day, author: "Paula Herlo", now: Self.now)
        let story = try #require(result.articles.first { $0.url.absoluteString == address })
        #expect(story.taggedPerson == "Paula Herlo")
        // The page is not signed by the journalist, and nothing says it is.
        #expect(story.author == nil)
    }

    @Test("From 2017 the month's file fills in, and a list that breaks off does not hide it")
    func sitemap() async throws {
        let day = CalendarDay.literal(2018, 5, 14), entries = (1...3).map { ("https://stirileprotv.ro/stiri/social/din-harta-site-ului-\($0).html", "2018-05-14T1\($0):00:00+03:00") }
            + [("https://stirileprotv.ro/stiri/social/din-alta-zi-a-lunii.html", "2018-05-20T10:00:00+03:00"), ("https://protv.md/stiri/a-ajuns-gresit-aici.html", "2018-05-14T10:00:00+03:00")]
        let map = Data(ArchiveFixtures.urlset(entries).utf8)
        let result = await ProTVArchive(client: RouteStub { $0.hasSuffix("/sitemap/2018.05.xml") ? (200, map) : ($0.contains("ultimele") ? (503, Data()) : nil) })
            .fetchProTVArticles(forDateRange: day...day, now: Self.now)
        #expect(result.articles.count == 3)
        #expect(result.tiers == [.sitemap] && result.isComplete)
        #expect(result.failure != nil)

        let site = SimulatedProTV()
        // The list was read whole, and the site has none of the three any more.
        let both = await ProTVArchive(client: site.client { $0.hasSuffix("/sitemap/2018.05.xml") ? (200, map) : nil }).fetchProTVArticles(forDateRange: day...day, now: Self.now)
        #expect(Self.ids(both.articles) == site.all(from: day, to: day) && both.isComplete)
    }

    /// A page of today's site, as its metadata dates it.
    static func page(_ title: String, _ published: String, at address: String) -> Data {
        Data("""
        <html><head><title>\(title)</title><link rel="canonical" href="\(address)"><meta property="og:title" content="\(title)">
        <meta property="article:published_time" content="\(published)"></head><body><h1>\(title)</h1><p>Textul știrii.</p></body></html>
        """.utf8)
    }

    @Test("A story only the month's file has on a day is dated by its own page: an edit does not move it, and a dead address is dropped")
    func editedLater() async throws {
        let day = CalendarDay.literal(2023, 5, 14), site = SimulatedProTV(), base = "https://stirileprotv.ro/stiri/social/"
        let names = ["publicata-in-ziua-ceruta", "publicata-cu-o-zi-inainte", "mutata-la-alta-sectiune", "trimisa-la-prima-pagina", "scoasa-dar-salvata", "site-ul-nu-raspunde"]
        let map = Data(ArchiveFixtures.urlset(names.map { ("\(base)\($0).html", "2023-05-14T10:53:44+03:00") }).utf8)
        let home = Data("<html><head><link rel=\"canonical\" href=\"https://stirileprotv.ro/\"></head><body><h1>Știrile ProTV</h1></body></html>".utf8)
        let moved = "https://stirileprotv.ro/stiri/actualitate/mutata-la-alta-sectiune.html"
        let client = site.client { address in
            switch address {
            case let x where x.hasSuffix("/sitemap/2023.05.xml"): (200, map)
            case let x where x.contains(names[0]): (200, Self.page("O știre publicată în ziua cerută", "2023-05-14T09:12:00+03:00", at: x))
            case let x where x.contains(names[1]): (200, Self.page("O știre publicată cu o zi înainte", "2023-05-13T21:29:00+03:00", at: x))
            case let x where x.contains(names[2]): (200, Self.page("O știre mutată la altă secțiune", "2023-05-14T08:00:00+03:00", at: moved))
            case let x where x.contains(names[3]): (200, home)
            case let x where x.contains(names[5]): (503, Data())
            default: (404, Data())
            }
        }
        let recovery = ProTVRecovery(pages: client) { url in
            guard url.absoluteString == "https://web.archive.org/web/20230514075344id_/\(base)scoasa-dar-salvata.html" else { throw URLError(.timedOut) }
            return Self.oldPage("O știre scoasă, dar salvată", "14 mai 2023, 07:05")
        }
        let store = try ArticleStore(fileURL: TestFolder.root.appending(path: "edited-\(UUID().uuidString).sqlite"))
        // Search had read the month's file before.
        await store.indexMetadata(names.map { name in
            let url = URL(string: "\(base)\(name).html")!
            return ArticleListingParser.article(url: url, title: SitemapParser.title(fromSlug: url), summary: "", imageURL: nil,
                                                published: day.start.addingTimeInterval(39_224), author: nil, source: .protv, precision: .day)
        })
        let archive = ProTVArchive(client: client, store: store, recovery: recovery)
        let result = await archive.fetchProTVArticles(forDateRange: day...day, now: Self.now)
        let listed = site.all(from: day, to: day), extra = Dictionary(uniqueKeysWithValues: result.articles.filter { !listed.contains($0.id) }.map { ($0.url.lastPathComponent, $0) })
        #expect(Set(extra.keys) == Set([0, 2, 4, 5].map { names[$0] + ".html" }))
        #expect(extra["publicata-in-ziua-ceruta.html"].map { ProTVLegacyPageTests.bucharest.string(from: $0.publishedAt) }?.hasPrefix("2023-05-14 09:12") == true)
        #expect(extra["publicata-in-ziua-ceruta.html"]?.title == "O știre publicată în ziua cerută")
        #expect(extra["mutata-la-alta-sectiune.html"]?.url.absoluteString == moved)
        #expect(extra["scoasa-dar-salvata.html"]?.archivedCopyURL != nil)
        #expect(extra["site-ul-nu-raspunde.html"]?.effectiveDatePrecision == .day)
        // The index knows it too, so the day is not refilled with them.
        #expect(await store.storedDate(id: "\(base)publicata-cu-o-zi-inainte.html")?.precision == .second)
        #expect(await store.articles(on: .literal(2023, 5, 13), source: .protv).map(\.url.lastPathComponent) == ["publicata-cu-o-zi-inainte.html"])
        #expect(await store.storedDate(id: "\(base)trimisa-la-prima-pagina.html")?.precision == .unknown)
        #expect(await store.articles(on: day, source: .protv).contains { $0.url.lastPathComponent == "trimisa-la-prima-pagina.html" } == false)
        // Asked once: only the one that did not answer is tried again.
        let asked = names.map { client.requests(containing: $0).count }
        let again = await archive.fetchProTVArticles(forDateRange: day...day, now: Self.now).articles
        #expect(Self.ids(again) == Self.ids(result.articles) && again.filter { $0.archivedCopyURL != nil }.count == 1)
        let askedAgain = zip(names, asked).map { client.requests(containing: $0).count - $1 }
        #expect(askedAgain == [0, 0, 0, 0, 0, 1])
    }

    @Test("Ediție pe dată and Briefing let go of a story that was only edited on the day, also when the day is opened again")
    func editedLaterInAnEdition() async throws {
        let day = CalendarDay.literal(2023, 5, 14), site = SimulatedProTV(), base = "https://stirileprotv.ro/stiri/social/"
        let names = ["publicata-in-ziua-ceruta", "publicata-cu-o-zi-inainte", "trimisa-la-prima-pagina", "mutata-la-o-stire-din-lista"]
        let ids = names.map { "\(base)\($0).html" }
        let map = Data(ArchiveFixtures.urlset(ids.map { ($0, "2023-05-14T10:53:44+03:00") }).utf8)
        let listed = site.all(from: day, to: day)
        let target = try #require(listed.sorted().first)
        let client = site.client { address in
            switch address {
            case let x where x.hasSuffix("/sitemap/2023.05.xml"): (200, map)
            case let x where x.contains(names[0]): (200, Self.page("O știre publicată în ziua cerută", "2023-05-14T09:12:00+03:00", at: x))
            case let x where x.contains(names[1]): (200, Self.page("O știre publicată cu o zi înainte", "2023-05-13T21:29:00+03:00", at: x))
            case let x where x.contains(names[2]): (200, Data("<html><head><link rel=\"canonical\" href=\"https://stirileprotv.ro/\"></head></html>".utf8))
            case let x where x.contains(names[3]): (200, Self.page("O știre din listă", "2023-05-14T08:00:00+03:00", at: target))
            default: (404, Data())
            }
        }
        let store = try ArticleStore(fileURL: TestFolder.root.appending(path: "editie-\(UUID().uuidString).sqlite"))
        // The index already had one of them on this day: the page shows it before the site answers.
        let url = try #require(URL(string: ids[1]))
        await store.indexMetadata([ArticleListingParser.article(url: url, title: SitemapParser.title(fromSlug: url), summary: "", imageURL: nil,
                                                                published: day.start.addingTimeInterval(39_224), author: nil, source: .protv, precision: .day)])
        let service = DateArchiveService(client: client, store: store, protv: ProTVArchive(client: client, store: store))
        // A page that fills as the updates come, as the edition and the briefing do.
        let shown = Mutex(BriefingDayCache.Day())
        let local = await store.articles(on: day)
        #expect(Self.ids(local) == [ids[1]])
        shown.withLock { $0.add(local) }
        let result = await service.articles(on: day, sources: [.protv], now: Self.now) { update in
            shown.withLock { page in
                page.remove(update.dropped)
                page.add(update.articles)
            }
        }
        let expected = listed.union([ids[0]])
        #expect(Self.ids(result.articles) == expected && result.statuses[.protv] == .found(expected.count))
        #expect(result.dropped == Set(ids[1...]))
        #expect(shown.withLock { Self.ids($0.articles) } == expected)
        // Kept so in the index, where the day is read from next time.
        #expect(Self.ids(await store.articles(on: day)) == expected)
        let asked = client.requestCount
        let again = await service.articles(on: day, sources: [.protv], now: Self.now)
        #expect(Self.ids(again.articles) == expected && client.requestCount == asked)
        let fresh = await service.articles(on: day, sources: [.protv], isFresh: true, now: Self.now.addingTimeInterval(1200))
        #expect(Self.ids(fresh.articles) == expected)
        #expect(Self.ids(await store.articles(on: day)) == expected)
    }

    @Test("What this Mac already has shows first, without waiting for the site")
    func local() async throws {
        let store = try ArticleStore(fileURL: TestFolder.root.appending(path: "tiers-\(UUID().uuidString).sqlite"))
        let site = SimulatedProTV(), day = CalendarDay.literal(2011, 5, 14)
        let first = await ProTVArchive(client: site.client(), store: store).fetchProTVArticles(forDateRange: day...day, now: Self.now)
        await store.storeArchive(first.articles)

        let updates = Mutex<[Int]>([])
        let offline = await ProTVArchive(client: RouteStub { _ in (503, Data()) }, store: store)
            .fetchProTVArticles(forDateRange: day...day, now: Self.now) { progress in updates.withLock { $0.append(progress.articles.count) } }
        #expect(updates.withLock { $0.first } == first.articles.count)
        #expect(Self.ids(offline.articles) == Self.ids(first.articles))
        #expect(offline.tiers == [.local])
        #expect(offline.failure != nil && !offline.isComplete)
    }

    @Test("Stopping ends the reading at once")
    func cancellation() async throws {
        let site = SimulatedProTV(), pages = Mutex(0)
        let client = site.client()
        let task = Task {
            await ProTVArchive(client: client).fetchProTVArticles(forDateRange: .literal(2012, 1, 1) ... .literal(2012, 12, 31), now: Self.now) { _ in
                if pages.withLock({ $0 += 1; return $0 }) == 3 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        let result = await task.value
        #expect(!result.articles.isEmpty && !result.isComplete && result.failure == nil)
        #expect(client.requestCount < 15)
    }

    // MARK: Copies

    /// A page of 2012 as the archive kept it, before the site had metadata.
    static func oldPage(_ title: String, _ date: String) -> Data {
        Data("""
        <html><head><title>\(title) - Stirile ProTV</title></head><body><div class="data">Miercuri, 9 Mai 2018</div>
        <h1>\(title)</h1><div class="info">\(date)</div><p>Textul stirii, asa cum a fost publicat atunci de redactie, cu destule cuvinte cat sa fie un articol.</p></body></html>
        """.utf8)
    }

    @Test("Saved addresses: the live page first, the copy only when the site has none, and never dated by the day of the copy")
    func recovery() async throws {
        let live = try Fixture.data("protv_archive_2012_1.html"), other = try Fixture.data("protv_archive_2013_1.html")
        let site = SimulatedProTV(), day = CalendarDay.literal(2012, 5, 14), listed = site.all(from: day, to: day)
        let liveURL = "https://stirileprotv.ro/stiri/international/cazul-claudiu-crulic-are-o-trista-continuare-un-roman-aflat-in-greva-foamei-a-murit-in-italia.html"
        let base = "http://www.stirileprotv.ro:80/stiri/"
        // Addresses the archive saved in those days.
        let known = try #require(listed.sorted().first { $0.contains("/actualitate/") })
        let list = """
        \(known.replacing("https://", with: "http://")) 20120514101500
        \(liveURL) 20120515090000
        \(base)social/disparuta-de-pe-site.html 20120514210000
        \(base)social/trimisa-la-prima-pagina.html 20120514220000
        \(base)ardeal/antrenament-pentru-cutremur.html 20120514230000
        \(base)social/copie-dintr-o-alta-zi.html 20120515010000
        \(base)social/copie-fara-nicio-data.html 20120515020000
        \(base)social/site-ul-nu-raspunde.html 20120515030000
        http://protv.md/stiri/actualitate/o-stire-de-la-chisinau.html 20120514101500
        http://adevarul.ro/stiri/articol-de-la-parteneri.html 20120514101500
        http://stirileprotv.ro/cautare/?q=x 20120514101500

        """
        let home = Data("<html><head><link rel=\"canonical\" href=\"https://stirileprotv.ro/\"></head><body><h1>Stirile ProTV</h1></body></html>".utf8)
        let client = site.client { address in
            switch address {
            case liveURL: (200, live)
            case let x where x.contains("trimisa-la-prima-pagina"): (200, home)
            case let x where x.contains("antrenament-pentru-cutremur"): (200, other)
            case let x where x.contains("site-ul-nu-raspunde"): (500, Data())
            default: (404, Data())
            }
        }
        let copies = Mutex<[String]>([])
        let recovery = ProTVRecovery(pages: client) { url in
            if url.path().contains("/cdx/") { return Data(list.utf8) }
            copies.withLock { $0.append(url.absoluteString) }
            return switch url.absoluteString {
            case let x where x.contains("disparuta-de-pe-site"): Self.oldPage("O stire care a disparut de pe site", "Luni, 14 Mai 2012 19:32")
            case let x where x.contains("trimisa-la-prima-pagina"): Self.oldPage("O stire trimisa la prima pagina", "14 mai 2012, 08:05")
            case let x where x.contains("copie-dintr-o-alta-zi"): Self.oldPage("O stire dintr-o alta zi", "Vineri, 11 Mai 2012 12:00")
            default: Data("<html><body><h1>O pagina fara nicio data</h1></body></html>".utf8)
            }
        }
        let result = await ProTVArchive(client: client, recovery: recovery).fetchProTVArticles(forDateRange: day...day, now: Self.now)
        let found = Dictionary(uniqueKeysWithValues: result.articles.filter { !listed.contains($0.id) }.map { ($0.url.lastPathComponent, $0) })
        #expect(Set(found.keys) == ["cazul-claudiu-crulic-are-o-trista-continuare-un-roman-aflat-in-greva-foamei-a-murit-in-italia.html",
                                    "disparuta-de-pe-site.html", "trimisa-la-prima-pagina.html"])
        // Still on the site: the site's page counts, not the copy.
        let kept = try #require(found.values.first { $0.url.absoluteString == liveURL })
        #expect(kept.archivedCopyURL == nil && !copies.withLock { $0.contains { $0.contains("crulic") } })
        #expect(ProTVLegacyPageTests.bucharest.string(from: kept.publishedAt).hasPrefix("2012-05-14 16:53"))
        // Gone: read from the copy, and marked.
        let gone = try #require(found["disparuta-de-pe-site.html"])
        #expect(gone.archivedCopyURL?.absoluteString == "https://web.archive.org/web/20120514210000id_/http://www.stirileprotv.ro:80/stiri/social/disparuta-de-pe-site.html")
        #expect(ProTVLegacyPageTests.bucharest.string(from: gone.publishedAt).hasPrefix("2012-05-14 19:32"))
        #expect(gone.url.scheme == "https" && gone.url.port == nil)
        #expect(ProTVLegacyPageTests.bucharest.string(from: try #require(found["trimisa-la-prima-pagina.html"]).publishedAt).hasPrefix("2012-05-14 08:05"))
        // What the list already showed is not opened again, and no other site is ever asked.
        #expect(client.requests(containing: known.split(separator: "/").last.map(String.init) ?? "").isEmpty)
        #expect(!client.requested.contains { $0.contains("protv.md") || $0.contains("adevarul") || $0.contains("cautare") })
        #expect(result.recovery.live == 1 && result.recovery.copies == 2 && result.recovery.checked == 7)
        #expect(result.tiers == [.list, .copies])
        #expect(Set(result.articles.map(\.id)).count == result.articles.count)
    }

    @Test("When the archive refuses, it is left alone, and the lists still count")
    func refusedArchive() async throws {
        let site = SimulatedProTV(), asked = Mutex(0)
        let recovery = ProTVRecovery(pages: site.client()) { _ in asked.withLock { $0 += 1 }; throw URLError(.timedOut) }
        let archive = ProTVArchive(client: site.client(), recovery: recovery)
        for day in [CalendarDay.literal(2012, 5, 14), .literal(2012, 5, 15)] {
            let result = await archive.fetchProTVArticles(forDateRange: day...day, now: Self.now)
            #expect(Self.ids(result.articles) == site.all(from: day, to: day) && result.isComplete)
        }
        #expect(asked.withLock { $0 } == 1)
    }

    // MARK: Search and Ediție

    @Test("Search: a month of 2014 without words, one part of the site, and an all-time author")
    func search() async throws {
        let site = SimulatedProTV()
        let service = ArchiveSearchService(client: site.client(), health: SourceHealthTracker())
        let month = try #require(PeriodQueryParser.parse("decembrie 2014", now: Self.now)?.period)
        let query = SearchQuery(text: "", sources: [.protv], period: month, subsites: ["inspectorul-pro"], isBrowsing: true)
        var cursor = ArchiveCursor(), found: [String: Article] = [:]
        for _ in 0..<40 {
            let step = await service.step(source: .protv, query: query, cursor: cursor, now: Self.now)
            for article in step.articles ?? [] where SearchMatcher.matches(article, query: query) { found[article.id] = article }
            cursor = step.cursor
            if step.state == .complete { break }
        }
        let wanted = site.all(from: .literal(2014, 12, 1), to: .literal(2014, 12, 31)).filter { $0.contains("/inspectorul-pro/") }
        #expect(!wanted.isEmpty && wanted.isSubset(of: Set(found.keys)))
    }

    @Test("Ediție pe dată: a day of each decade, remembered, and asked again only when the person does")
    func edition() async throws {
        let store = try ArticleStore(fileURL: TestFolder.root.appending(path: "editie-\(UUID().uuidString).sqlite"))
        let site = SimulatedProTV(), client = site.client()
        let service = DateArchiveService(client: client, store: store, protv: ProTVArchive(client: client, store: store))
        for day in [CalendarDay.literal(2009, 6, 6), .literal(2015, 10, 31)] {
            let result = await service.articles(on: day, sources: [.protv], now: Self.now)
            #expect(Self.ids(result.articles) == site.all(from: day, to: day))
            await store.storeArchive(result.articles)
            await store.recordArchiveDay(day, source: .protv, now: Self.now)
            let asked = client.requestCount
            let again = await service.articles(on: day, sources: [.protv], now: Self.now)
            #expect(Self.ids(again.articles) == Self.ids(result.articles))
            #expect(client.requestCount == asked)
            _ = await service.articles(on: day, sources: [.protv], isFresh: true, now: Self.now.addingTimeInterval(1200))
            #expect(client.requestCount > asked)
        }
        let before = await service.articles(on: .literal(2008, 1, 1), sources: [.protv], now: Self.now)
        #expect(before.statuses[.protv] == .unavailable("arhiva publică începe în iulie 2008"))
    }
}
