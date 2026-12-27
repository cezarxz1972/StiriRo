import Foundation
import Testing
@testable import StiriCore

/// Real Știrile ProTV pages captured in December 2026 (scripts and styles trimmed): stories of
/// 2019, 2021, 2024 and 2025, and Sabrina Saghin's author page.
@Suite("Știrile ProTV archive and videos")
struct ProTVArchiveAndVideoTests {
    static let now = RomanianDateParser.parse("2026-12-24T12:00:00+02:00")!.date

    static func story(_ url: String, author: String? = nil) -> Article {
        Article(id: URLCanonicalizer.canonical(URL(string: url)!), source: .protv, title: "Titlu destul de lung pentru o știre", summary: "",
                url: URL(string: url)!, imageURL: nil, publishedAt: now, category: .actualitate, rawCategory: nil, isNoise: false,
                author: author, datePrecision: .unknown)
    }

    // MARK: Only stirileprotv.ro

    @Test("protv.md is never Știrile ProTV, whatever the shape of the address", arguments: [
        "https://protv.md/stiri/actualitate/o-stire-de-la-chisinau.html", "https://www.protv.md/stiri/a-b-c-d.html",
        "https://stiri.protv.md/a-b-c-d.html", "https://PROTV.MD/x", "https://protv.md./x", "https://stirileprotv.ro.protv.md/stiri/a-b.html",
        "https://stirileprotv.ro/redirect?url=https%3A%2F%2Fprotv.md%2Fstiri%2Fa-b-c.html",
    ])
    func foreign(_ address: String) throws {
        let url = try #require(URL(string: address))
        #expect(ProTVArchiveService.isForeign(url))
        #expect(!ProTVArchiveService.isStory(url))
    }

    @Test("stirileprotv.ro stays, also when a story is about protv.md")
    func own() throws {
        for address in ["https://stirileprotv.ro/stiri/actualitate/protv-md-a-primit-licenta-noua-in-moldova.html",
                        "https://www.stirileprotv.ro/stiri/actualitate/guvernul-a-adoptat-bugetul-pe-anul-viitor.html"] {
            let url = try #require(URL(string: address))
            #expect(!ProTVArchiveService.isForeign(url))
            #expect(ProTVArchiveService.isStory(url))
        }
    }

    @Test("protv.md is left out of listings, sitemaps and redirects")
    func foreignIngestion() throws {
        let html = """
        <article class="article-card"><a href="https://protv.md/stiri/actualitate/o-stire-de-la-chisinau-destul-de-lunga.html"><h2>O știre de la Chișinău destul de lungă</h2></a></article>
        <article class="article-card"><a href="https://stirileprotv.ro/stiri/actualitate/o-stire-de-la-bucuresti-destul-de-lunga.html"><h2>O știre de la București destul de lungă</h2></a></article>
        """
        let listed = ArchiveSearchProvider.parse(Data(html.utf8), format: .html, source: .protv, now: Self.now)
        #expect(listed.map { $0.url.host() } == ["stirileprotv.ro"])

        let volume = SitemapVolume(urls: [], first: .literal(2021, 9, 1), last: .literal(2021, 9, 30))
        let entries = ["https://protv.md/stiri/actualitate/alegeri-in-moldova-rezultate-finale.html", "https://stirileprotv.ro/stiri/actualitate/alegeri-in-moldova-rezultate-finale.html"]
            .map { SitemapEntry(url: URL(string: $0)!, date: volume.first.start, title: nil, imageURL: nil) }
        #expect(SitemapMatcher.articles(from: entries, volume: volume, source: .protv).map { $0.url.host() } == ["stirileprotv.ro"])
        #expect(ProTVArchiveService.authorSlugs(in: [SitemapEntry(url: URL(string: "https://protv.md/autor/ion-pop/")!, date: nil, title: nil, imageURL: nil)]).isEmpty)

        let own = URL(string: "https://stirileprotv.ro/a.html"), foreign = URL(string: "https://protv.md/a.html")
        #expect(HTTPClient.RedirectPolicy.leavesProTV(to: foreign, from: own))
        #expect(!HTTPClient.RedirectPolicy.leavesProTV(to: own, from: own))
    }

    // MARK: Listings

    @Test("Author page of December 2026: the menu that never closes no longer hides the stories")
    func authorPage() throws {
        let html = try Fixture.string("protv_author.html")
        // The site closes `<nav class="navbar">` with `</navbar>`.
        #expect(html.contains("</navbar>"))
        let articles = ArchiveSearchProvider.parse(Data(html.utf8), format: .html, source: .protv, now: Self.now)
        #expect(articles.count == 8)
        #expect(articles.allSatisfy { $0.hasVerifiedDate })
        #expect(articles.first?.publishedAt == RomanianDateParser.parse("2026-12-17T15:20:48+02:00")?.date)
        // The "VEZI LIVE" strip above every page is not one of the journalist's stories.
        #expect(!articles.contains { $0.title.contains("VEZI") })
        // Cards say which stories have a video.
        #expect(articles.filter { $0.hasVideo == true }.count == 2)
        #expect(articles.filter { $0.hasVideo == false }.count == 6)
        #expect(AuthorQueryResolver.heading(authorPage: html, query: "saghin sabrina") == "Sabrina Saghin")
        let pager = ListingPager(html: html, parameter: .page, path: "sabrina-saghin")
        #expect((pager.last ?? 0) > 31)
    }

    @Test("An element that never closes loses only its opening tag")
    func unclosedElement() {
        let html = "<nav class=\"menu\"><a href=\"/a\">Meniu</a><main><p>Rezultate</p></main>"
        #expect(ListingRegion.mainContent(html).contains("<p>Rezultate</p>"))
        #expect(!ListingRegion.mainContent("<nav><a>Meniu</a></nav><p>Text</p>").contains("Meniu"))
    }

    // MARK: Sitemaps

    /// Lines of the real files of September 2021 and December 2026.
    static func sitemap(_ lines: [(String, String)]) -> Data {
        Data(("<?xml version=\"1.0\" encoding=\"UTF-8\"?><urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">"
              + lines.map { "<url><loc>https://stirileprotv.ro/\($0.0).html</loc><lastmod>\($0.1)</lastmod></url>" }.joined() + "</urlset>").utf8)
    }

    @Test("Monthly sitemaps: words matched without diacritics, days trusted only inside the month")
    func sitemaps() throws {
        let entries = SitemapParser.entries(Self.sitemap([
            ("stiri/actualitate/tragedie-pe-drumul-european-584-in-apropiere-de-braila-doi-barbati-si-au-pierdut-viata", "2021-09-30T07:52:00+03:00"),
            ("stiri/politic/sedinta-de-guvern-pe-tema-bugetului", "2021-09-12T10:00:00+03:00"),
            ("stiri/politic/sedinta-coalitiei-amanata-din-nou", "2023-02-01T10:00:00+02:00"),
        ]))
        #expect(entries.count == 3)
        #expect(entries.filter { SitemapMatcher.matches($0, words: SearchMatcher.terms("tragedie Brăila")) }.count == 1)
        let meetings = entries.filter { SitemapMatcher.matches($0, words: SearchMatcher.terms("Ședința")) }
        #expect(meetings.count == 2)
        let volume = SitemapVolume(urls: [], first: .literal(2021, 9, 1), last: .literal(2021, 9, 30))
        let articles = SitemapMatcher.articles(from: meetings, volume: volume, source: .protv)
        #expect(articles[0].datePrecision == .day)
        // Edited in 2023: when it appeared is not known, and is never made up.
        #expect(articles[1].datePrecision == .unknown)
    }

    @Test("Volumes: January 2017 to this month, only those of the period, newest first")
    func volumes() {
        let all = ProTVArchiveService.sitemapVolumes(for: .allTime, now: Self.now)
        #expect(all.count == 120)
        #expect(all.first?.urls.first?.absoluteString == "https://stirileprotv.ro/sitemap/2026.12.xml")
        #expect(all.last?.urls.first?.absoluteString == "https://stirileprotv.ro/sitemap/2017.01.xml")
        let days = ArchiveDateFilter.customRange(from: .literal(2022, 1, 30), to: .literal(2022, 2, 2))
        #expect(ProTVArchiveService.sitemapVolumes(for: days, now: Self.now).map(\.first) == [.literal(2022, 2, 1), .literal(2022, 1, 1)])
        #expect(ProTVArchiveService.sitemapVolumes(for: .year(2015), now: Self.now).isEmpty)
    }

    @Test("Sitemap cache: a past month is read once, survives a restart, and an old copy answers offline")
    func sitemapCache() async throws {
        let folder = TestFolder.root.appending(path: "sitemaps-\(UUID().uuidString)")
        let url = URL(string: "https://stirileprotv.ro/sitemap/2021.09.xml")!
        let stub = PagedStub()
        stub.set(url.absoluteString, String(decoding: Self.sitemap([("stiri/politic/sedinta-de-guvern-pe-tema-bugetului", "2021-09-12T10:00:00+03:00")]), as: UTF8.self))
        let closed = CalendarDay.literal(2021, 10, 1).start
        for _ in 0..<2 {
            let cache = SitemapDiskCache(directory: folder, client: stub)
            #expect(await cache.entries(url, closedSince: closed, now: Self.now)?.count == 1)
        }
        #expect(stub.requestCount == 1)
        let offline = SitemapDiskCache(directory: folder, client: PagedStub())
        #expect(await offline.entries(url, closedSince: closed, now: Self.now.addingTimeInterval(90 * 86_400))?.count == 1)
        let empty = SitemapDiskCache(directory: nil, client: PagedStub())
        #expect(await empty.entries(url, closedSince: closed, now: Self.now) == nil)
    }

    // MARK: Bylines

    @Test("Bylines on real pages: 2021, 2025 and the correspondent named in the text")
    func bylines() throws {
        func author(_ fixture: String, _ url: String) throws -> String? {
            PageMetadataParser.parse(html: try Fixture.string(fixture), url: URL(string: url)!).author
        }
        #expect(try author("protv_2021_video.html", "https://stirileprotv.ro/stiri/actualitate/a.html") == "Marius Grama")
        #expect(try author("protv_2021_no_video.html", "https://stirileprotv.ro/stiri/actualitate/b.html") == "Alexandra Manta")
        #expect(try author("protv_2025_video.html", "https://stirileprotv.ro/stiri/social/c.html") == "Bianca Ghiță")
        // Signed by the desk; the reporter is named in the text.
        #expect(try author("protv_signoff.html", "https://stirileprotv.ro/stiri/ilikeit/d.html") == "Rareș Năstase")
    }

    @Test("Sign-offs name the journalist", arguments: [
        ("Corespondent Știrile ProTV: Rareș Năstase", "Rareș Năstase"), ("Reporter: Paula Herlo", "Paula Herlo"),
        ("Material realizat de Silviu Paraschiv", "Silviu Paraschiv"), ("Un reportaj semnat de Paula Herlo, duminică", "Paula Herlo"),
        ("Un reportaj de Cosmin Savu", "Cosmin Savu"), ("Rareș Năstase, corespondent Știrile PROTV: „Vedem ani secetoși”", "Rareș Năstase"),
        ("de Cristian Matei", "Cristian Matei"),
    ])
    func signOffs(_ text: String, _ name: String) {
        #expect(SignOff.journalist(in: text) == name)
    }

    @Test("Interview lines name nobody", arguments: [
        "Corespondent ProTV: „De aici a fost șocată anul trecut”", "Reporter: Și ea când se întorcea?", "Reporter: De ce a fost aprobat masterplanul?",
        "Material realizat de Știrile ProTV", "de la București la Iași",
        // Someone the story is about, or no one at all (live pages of 2010 and 2018).
        "Costurile proiectului prezentat de Impact Developer & Contractor", "Pensia va fi reprezentată de Numărul Total de Puncte acumulat",
        "Ion Popescu, reporter Antena 1, a fost agresat", "Colegul nostru Ion Popescu a votat împotrivă, a spus deputatul",
        "Reporter: Ion Popescu, ce părere aveți?", "Andreea Esca, prezentatoarea Știrilor PRO TV, a fost premiată",
    ])
    func notSignOffs(_ text: String) {
        #expect(SignOff.journalist(in: text) == nil)
    }

    @Test("Whoever presents a programme signs its clips, not the stories that mention it")
    func presenters() {
        let text = "Știrile ProTV de la ora 19:00, prezentate de Andreea Esca"
        #expect(SignOff.journalist(in: text) == nil && SignOff.journalist(in: text, isClip: true) == "Andreea Esca")
        #expect(SignOff.journalist(in: "Proiectul prezentat de Impact Construct", isClip: true) == nil)
        #expect(SignOff.journalist(in: "Reporter: Ion Popescu, cameraman: Dan Ionescu") == "Ion Popescu")
    }

    // MARK: Videos

    @Test("Own video on pages of 2019, 2021 and 2025, with its length and file", arguments: [
        ("protv_2019_video.html", 108.0), ("protv_2021_video.html", 40), ("protv_2025_video.html", 82), ("protv_signoff.html", 358),
    ])
    func video(_ fixture: String, _ seconds: Double) throws {
        let html = try Fixture.string(fixture), url = URL(string: "https://stirileprotv.ro/stiri/actualitate/a.html")!
        let facts = VideoProbe.facts(html: html, url: url)
        #expect(facts.hasVideo)
        #expect(facts.duration == seconds)
        #expect(facts.url?.host() == "mn1.protv.ro")
        // The Reader plays the same file, with the outlet's own player to fall back on.
        let playable = try #require(ArticleExtractor.extract(html: html, url: url).video)
        #expect(playable.streamCandidates.contains { $0.host() == "mn1.protv.ro" && $0.pathExtension == "mp4" })
        #expect(playable.embedURL?.path().contains("/video/play/") == true)
    }

    @Test("Other stories' clips on the page are not its video")
    func noVideo() throws {
        let html = try Fixture.string("protv_2021_no_video.html"), url = URL(string: "https://stirileprotv.ro/stiri/actualitate/b.html")!
        #expect(html.contains("recommended-player") || html.contains("reel-player"))
        #expect(!VideoProbe.facts(html: html, url: url).hasVideo)
    }

    @Test("ISO lengths and their clock", arguments: [("PT1M48S", 108.0, "01:48"), ("PT2M45S", 165, "02:45"), ("PT40S", 40, "00:40"), ("PT34M6S", 2046, "34:06"), ("PT1H2M5S", 3725, "1:02:05"), ("165", 165, "02:45")])
    func durations(_ text: String, _ seconds: Double, _ clock: String) {
        #expect(VideoProbe.seconds(text) == seconds)
        #expect(VideoProbe.clock(seconds) == clock)
    }

    @Test("\"Doar video\": known videos only; unread pages wait as undecided")
    func videoOnly() {
        var with = Self.story("https://stirileprotv.ro/stiri/a/cu-video-propriu.html"), without = Self.story("https://stirileprotv.ro/stiri/a/fara-niciun-video.html")
        let unread = Self.story("https://stirileprotv.ro/stiri/a/pagina-necitita-inca.html")
        with.hasVideo = true
        without.hasVideo = false
        let results = ArchiveResults.build([with, without, unread], local: [], query: SearchQuery(text: "titlu", videoOnly: true))
        #expect(results.articles.map(\.id) == [with.id])
        #expect(results.undecided.map(\.id) == [unread.id])
        #expect(results.videoCount == 1)
    }

    @Test("Schema v12 keeps every story and finds videos again after a restart")
    func storedVideo() async throws {
        let file = TestFolder.root.appending(path: "video-\(UUID().uuidString).sqlite")
        let old = Self.story("https://stirileprotv.ro/stiri/a/stire-veche-din-arhiva.html"), clip = Self.story("https://stirileprotv.ro/stiri/a/stire-cu-videoclip.html")
        do {
            let store = try ArticleStore(fileURL: file)
            await store.storeArchive([old, clip])
            _ = await store.storeHydrated([clip.withVideo(VideoFacts(hasVideo: true, duration: 165))])
        }
        // A copy from before v12: the two columns do not exist yet.
        let before = try ArticleStoreFile(file)
        try before.rewindToV11()
        let store = try ArticleStore(fileURL: file)
        #expect(await store.userVersion() == ArticleStore.schemaVersion)
        #expect(await store.searchIndex(SearchQuery(text: "titlu")).count == 2)
        _ = await store.storeHydrated([clip.withVideo(VideoFacts(hasVideo: true, duration: 165))])
        let found = await store.searchIndex(SearchQuery(text: "titlu", videoOnly: true)).map(\.article)
        #expect(found.map(\.id) == [clip.id])
        #expect(found.first?.videoDuration == 165)
    }

    @Test("Pages of one site are spaced out after the first ones, ProTV's further apart; other sites do not wait")
    func pace() async {
        let paced = PacedFetcher(client: PagedStub(), burst: 3, interval: 1)
        let page = URL(string: "https://stirileprotv.ro/autor/sabrina-saghin/")!, now = Self.now
        var waits: [TimeInterval] = []
        for _ in 0..<5 { waits.append(await paced.reserve(page, now: now)) }
        #expect(waits == [0, 0, 0, 5, 10])
        let other = URL(string: "https://www.digi24.ro/cautare?q=x")!
        waits = []
        for _ in 0..<5 { waits.append(await paced.reserve(other, now: now)) }
        #expect(waits == [0, 0, 0, 1, 2])
        // The allowance fills up again.
        #expect(await paced.reserve(page, now: now.addingTimeInterval(60)) == 0)
    }
}

private struct ArticleStoreFile {
    let db: SQLiteDatabase
    init(_ file: URL) throws { db = try SQLiteDatabase(path: file.path(percentEncoded: false)) }

    func rewindToV11() throws {
        try db.execute("DROP INDEX IF EXISTS catalog_video")
        try db.execute("ALTER TABLE catalog DROP COLUMN has_video")
        try db.execute("ALTER TABLE catalog DROP COLUMN video_duration")
        try db.execute("PRAGMA user_version = 11")
    }
}
