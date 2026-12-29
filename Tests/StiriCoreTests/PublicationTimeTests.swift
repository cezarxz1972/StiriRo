import Foundation
@testable import StiriCore
import Testing

/// Answers by URL; anything else is a 404. Records what was asked.
private actor PageStub: HTTPFetching {
    var pages: [String: String]
    private(set) var asked: [String] = []
    init(_ pages: [String: String]) { self.pages = pages }
    func set(_ html: String, for url: String) { pages[url] = html }
    func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
        asked.append(url.absoluteString)
        guard let page = pages[url.absoluteString] else { throw HTTPClient.HTTPError.status(404) }
        return .data(Data(page.utf8), HTTPValidators())
    }
}

private actor Box<T: Sendable> {
    var value: T
    init(_ value: T) { self.value = value }
    func set(_ new: T) { value = new }
}

@Suite("Publication time and last edit")
struct PublicationTimeTests {
    // Digi24, 24 December 2026: published 13:07:42, edited 14:09:26.
    private let tram = "https://www.digi24.ro/stiri/actualitate/social/video-imagini-cu-un-tanar-intr-un-tramvai-din-rahova-4093557"
    private let pace = "https://www.digi24.ro/stiri/externe/doua-saptamani-de-pace-moscova-acuza-incalcari-4093561"
    private func date(_ text: String) -> Date { RomanianDateParser.date(from: text)! }
    private var now: Date { date("2026-12-24T15:30:00+02:00") }

    private var feed: String {
        """
        <rss><channel>
        <item><title>Imagini cu un tânăr într-un tramvai din Rahova</title><link>\(tram)</link><pubDate>Thu, 24 Dec 2026 14:09:26 +0200</pubDate></item>
        <item><title>Două săptămâni de pace, Moscova acuză încălcări</title><link>\(pace)</link><pubDate>Thu, 24 Dec 2026 13:05:42 +0200</pubDate></item>
        </channel></rss>
        """
    }

    private func sitemap(_ rows: [(String, String)]) -> String {
        "<urlset>" + rows.map { "<url><loc>\($0.0)</loc><news:news><news:publication_date>\($0.1)</news:publication_date></news:news></url>" }.joined() + "</urlset>"
    }

    private func article(_ url: String, source: NewsSource = .protv, at published: Date, precision: DatePrecision = .second) -> Article {
        ArticleListingParser.article(url: URL(string: url)!, title: "Un titlu destul de lung", summary: "", imageURL: nil,
                                     published: published, author: "Ana Pop", source: source, precision: precision)
    }

    private func temporaryStore() throws -> ArticleStore {
        try ArticleStore(fileURL: TestFolder.root.appending(path: "times-\(UUID().uuidString).sqlite"))
    }

    @Test("Digi24's feed date is the last edit: the sitemap gives the publication time")
    func editStampedFeed() async throws {
        let stub = PageStub([
            "https://www.digi24.ro/rss": feed,
            DateArchiveProvider.digi24NewsSitemap.absoluteString: sitemap([(tram, "2026-12-24T13:07:42+02:00"), (pace, "2026-12-24T13:05:42+02:00")]),
        ])
        let layer = await LatestWireService.fetchRSS(source: .digi24, request: .init(client: stub))
        let items = LatestWire.merge(layer.candidates ?? [], firstSeen: [:], previousIDs: [])
        let edited = try #require(items.first { $0.article.url.absoluteString == tram })
        #expect(edited.timestamp == date("2026-12-24T13:07:42+02:00") && edited.hasTime)
        #expect(edited.article.outletEdit == date("2026-12-24T14:09:26+02:00"))
        let untouched = try #require(items.first { $0.article.url.absoluteString == pace })
        #expect(untouched.article.outletEdit == nil)

        // Astăzi reads the same feed.
        let snapshot = await FeedService(client: stub, health: SourceHealthTracker()).refresh(validators: [:], sources: [.digi24])
        guard case .fresh(let articles) = snapshot.results[.digi24] else { Issue.record("no feed"); return }
        #expect(articles.first { $0.url.absoluteString == tram }?.publishedAt == date("2026-12-24T13:07:42+02:00"))
    }

    @Test("Without the sitemap an edit time is never shown as the publication time")
    func sitemapMissing() async throws {
        let layer = await LatestWireService.fetchRSS(source: .digi24, request: .init(client: PageStub(["https://www.digi24.ro/rss": feed])))
        let items = LatestWire.merge(layer.candidates ?? [], firstSeen: [:], previousIDs: [])
        #expect(items.count == 2)
        #expect(items.allSatisfy { !$0.hasTime && !$0.article.hasVerifiedDate })
        // The page then gives the time, and the row moves to its place.
        let row = try #require(items.first { $0.article.url.absoluteString == tram })
        let page = #"<script type="application/ld+json">{"@type":"NewsArticle","datePublished":"2026-12-24 13:07:42","dateModified":"2026-12-24 14:09:26"}</script>"#
        let read = ArticleHydrator.result(html: page, for: row.article, relevance: nil).article
        let placed = try #require(LatestWire.applying([row.id: read], to: items).first { $0.id == row.id })
        #expect(placed.hasTime && placed.timestamp == date("2026-12-24T13:07:42+02:00"))
        #expect(placed.article.outletEdit == date("2026-12-24T14:09:26+02:00"))
    }

    @Test("A card without a date never takes its neighbour's")
    func neighbours() throws {
        let above = "https://www.digi24.ro/stiri/actualitate/sanatate/p-cum-previi-infectiile-urinare-4092685"
        let digi = """
            <article class="article"><h3><a href="\(above)">Cum previi infecțiile urinare?</a></h3><span><time datetime="2026-12-24T11:00:19+02:00">acum 5 ore</time></span></article>
            <article class="article"><h3><a href="\(tram)">Imagini cu un tânăr într-un tramvai din Rahova</a></h3></article>
            """
        let items = ArticleListingParser.items(html: digi, source: .digi24)
        #expect(items.first { $0.url.absoluteString == above }?.published?.date == date("2026-12-24T11:00:19+02:00"))
        #expect(items.first { $0.url.absoluteString == tram }?.published == nil)

        let first = "https://agerpres.ro/politic-extern/2026/12/24/retrospectiva-2026-ostilitatea-sua--1625382"
        let second = "https://agerpres.ro/economic/2026/12/24/consumatorii-casnici-de-gaze-naturale--1625396"
        let ticker = "https://agerpres.ro/comunicate/2026/12/24/comunicat-de-presa---ministerul-finantelor--1625384"
        let agerpres = """
            <div class="card card-overlay-bottom"><a class="badge">Politic Ex</a> 24-12-2026 12:00 <h3><a href="\(first)">RETROSPECTIVĂ 2026/Ostilitatea SUA</a></h3></div>
            <div class="card card-overlay-bottom"><a class="badge">Economic</a> 24-12-2026 13:59 <h3><a href="\(second)">Consumatorii casnici de gaze naturale</a></h3></div>
            <div class="row"><div class="col-12"> 13:09 - <a href="\(ticker)">Comunicat de presă - Ministerul Finanțelor</a></div></div>
            """
        let cards = ArticleListingParser.items(html: agerpres, source: .agerpres)
        #expect(cards.map(\.published?.date) == [date("2026-12-24T12:00:00+02:00"), date("2026-12-24T13:59:00+02:00"), date("2026-12-24T13:09:00+02:00")])
        let feed = HomepageFeedParser.items(html: agerpres, source: .agerpres)
        #expect(feed.prefix(2).map { RSSDateParser().date(from: $0.pubDate) } == [date("2026-12-24T12:00:00+02:00"), date("2026-12-24T13:59:00+02:00")])
    }

    @Test("A feed's time wins over a card's, and of two equal ones the earlier is the publication")
    func trust() throws {
        let url = "https://observatornews.ro/social/un-titlu-destul-de-lung-pentru-test-676631.html"
        let real = article(url, source: .observator, at: now.addingTimeInterval(-3600))
        let card = article(url, source: .observator, at: now.addingTimeInterval(-9000))
        for order in [[0, 1], [1, 0]] {
            let copies = [WireCandidate(article: real, precision: .minute), WireCandidate(article: card, precision: .second, isFromPage: true)]
            let item = try #require(LatestWire.merge(order.map { copies[$0] }, firstSeen: [:], previousIDs: [], now: now).first)
            #expect(item.timestamp == real.publishedAt)
            let feeds = [WireCandidate(article: real, precision: .second), WireCandidate(article: card, precision: .second)]
            let merged = try #require(LatestWire.merge(order.map { feeds[$0] }, firstSeen: [:], previousIDs: [], now: now).first)
            #expect(merged.timestamp == card.publishedAt && merged.article.outletEdit == real.publishedAt)
        }
    }

    @Test("A story an outlet dates again keeps its first time, across launches")
    func redated() async throws {
        let store = try temporaryStore()
        let url = "https://stirileprotv.ro/stiri/actualitate/un-titlu-destul-de-lung-pentru-test.html"
        let first = article(url, at: now.addingTimeInterval(-20 * 3600))
        await store.upsert([first])
        let again = article(url, at: now.addingTimeInterval(-60))
        let settled = try #require(await store.settlingDates([again]).first)
        #expect(settled.publishedAt == first.publishedAt && settled.outletEdit == again.publishedAt)
        await store.upsert([again])
        #expect(await store.storedDate(id: first.id)?.date == first.publishedAt)
        #expect(await store.cachedArticles(now: now).first?.outletEdit == again.publishedAt)
        // An earlier, equally exact time corrects a stored one.
        let earlier = article(url, at: now.addingTimeInterval(-30 * 3600))
        #expect(await store.settlingDates([earlier]).first?.publishedAt == earlier.publishedAt)
        // The same minute with and without seconds is one time, not an edit.
        let sameMinute = article(url, at: first.publishedAt.addingTimeInterval(31))
        let fresh = try temporaryStore()
        await fresh.upsert([first])
        #expect(await fresh.settlingDates([sameMinute]).first?.outletEdit == nil)
    }

    @Test("Schema v11 reopens recent Digi24 times and keeps them as the edit")
    func migration() async throws {
        let file = TestFolder.root.appending(path: "v11-\(UUID().uuidString).sqlite")
        let edited = article(tram, source: .digi24, at: Date.now.addingTimeInterval(-3600))
        let other = article("https://stirileprotv.ro/stiri/actualitate/alt-titlu-destul-de-lung.html", at: Date.now.addingTimeInterval(-3600))
        do { await (try ArticleStore(fileURL: file)).upsert([edited, other]) }
        try SQLiteDatabase(path: file.path(percentEncoded: false)).execute("PRAGMA user_version = 10")
        let store = try ArticleStore(fileURL: file)
        #expect(await store.userVersion() == ArticleStore.schemaVersion)
        #expect(await store.storedDate(id: edited.id)?.precision == .unknown)
        #expect(await store.storedDate(id: other.id)?.precision == .second)
        let real = article(tram, source: .digi24, at: edited.publishedAt.addingTimeInterval(-7200))
        let settled = try #require(await store.settlingDates([real]).first)
        #expect(settled.publishedAt == real.publishedAt)
        #expect(abs(try #require(settled.outletEdit).timeIntervalSince(edited.publishedAt)) < 1)
    }

    @Test("Edits in the first five minutes are still publishing; WordPress and pages give theirs")
    func edits() throws {
        let posted = now.addingTimeInterval(-3600)
        let story = article("https://hotnews.ro/un-titlu-destul-de-lung-pentru-test-2441521", source: .hotnews, at: posted)
        #expect(story.withOutletUpdate(posted.addingTimeInterval(2)).outletEdit == nil)
        #expect(story.withOutletUpdate(posted.addingTimeInterval(1800)).lastRevisedAt == posted.addingTimeInterval(1800))
        let json = #"[{"date":"2026-12-24T13:11:34","date_gmt":"2026-12-24T11:11:34","modified_gmt":"2026-12-24T13:09:33","link":"https://hotnews.ro/propunerea-majora-a-lui-zelenski-2441362","title":{"rendered":"Propunerea majoră a lui Zelenski"}}]"#
        let post = try #require(WordPressPostsParser.articles(from: Data(json.utf8), source: .hotnews, now: now).first)
        #expect(post.publishedAt == date("2026-12-24T13:11:34+02:00") && post.outletEdit == date("2026-12-24T15:09:33+02:00"))
    }

    @Test("Agerpres pages print their hour as text, in three languages")
    func agerpresPages() {
        let url = URL(string: "https://agerpres.ro/x")!
        let page = { (label: String) in PageMetadataParser.parse(html: "<ul><li class=\"nav-item\">\(label)</li></ul>", url: url) }
        #expect(page("Data: 24-12-2026 14:32").publishedAt == date("2026-12-24T14:32:00+02:00"))
        #expect(page("Data: 24-12-2026 14:32").publishedPrecision == .minute)
        #expect(page("Date: 2026-12-24 15:15:16").publishedAt == date("2026-12-24T15:15:16+02:00"))
        #expect(page("Dátum: 2026-12-24 13:59:34").publishedPrecision == .second)
    }

    @Test("Latest rows on screen are checked for edits, each page at most once in 15 minutes")
    func editChecks() async throws {
        let url = "https://stirileprotv.ro/stiri/actualitate/un-titlu-destul-de-lung-pentru-test.html"
        let published = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 7200).rounded(.down))
        let page = { (edit: Date) in
            "<meta property=\"article:published_time\" content=\"\(published.ISO8601Format())\"><meta property=\"article:modified_time\" content=\"\(edit.ISO8601Format())\">"
        }
        let stub = PageStub([url: page(published.addingTimeInterval(1800))])
        let store = try temporaryStore()
        let service = AuthorEnrichmentService(client: stub, store: store, gate: .roomy())
        let story = article(url, at: published)
        let found = Box<[String: Date]>([:])
        #expect(await service.enqueueEditCheck([story]) == 1)
        await service.drain(onBatch: { _ in }, onEdits: { await found.set($0) })
        #expect(await found.value[story.id] == published.addingTimeInterval(1800))
        #expect(await store.settlingDates([story]).first?.outletEdit == published.addingTimeInterval(1800))
        #expect(await service.enqueueEditCheck([story]) == 0)
        #expect(await service.enqueueEditCheck([story], now: .now.addingTimeInterval(16 * 60)) == 1)
        // Digi24 and HotNews already say it in their feed; old stories are left alone.
        #expect(await service.enqueueEditCheck([article(tram, source: .digi24, at: published),
                                                article(url + "?2", at: published.addingTimeInterval(-48 * 3600))]) == 0)
    }

    @Test("A story found without any date waits at the end of Latest, then takes its page's time")
    func undatedRows() throws {
        let clipURL = "https://www.digi24.ro/video/avertisment-de-la-bce-europenii-sfatuiti-sa-pastreze-bani-cash-acasa-4091461"
        let html = "<article><h3><a href=\"\(clipURL)\">Avertisment de la BCE: Europenii, sfătuiți să păstreze bani cash</a></h3></article>"
        let clip = try #require(GenericListingParser.articles(html: html, source: .digi24, now: now).first)
        let story = article("https://hotnews.ro/un-titlu-destul-de-lung-pentru-test-2441521", source: .hotnews, at: now.addingTimeInterval(-7200))
        let candidates = [WireCandidate(article: clip, precision: .day, isFromPage: true), WireCandidate(article: story, precision: .second)]
        let rows = LatestWire.merge(candidates, firstSeen: [clip.id: now], discovered: [clip.id], previousIDs: ["altceva"], now: now)
        #expect(rows.map(\.id) == [story.id, clip.id])
        #expect(rows.last?.hasTime == false && rows.last?.isNew == false)
        #expect(rows.first?.isNew == true)

        // Digi24's /video/ pages print the time only as `uploadDate`.
        let page = PageMetadataParser.parse(html: #"<script type="application/ld+json">{"@type":"VideoObject","uploadDate":"2026-12-24 15:32:22"}</script>"#, url: clip.url)
        #expect(page.publishedAt == date("2026-12-24T15:32:22+02:00") && page.publishedPrecision == .second)
        let read = clip.withVerifiedDate(now.addingTimeInterval(-60))
        let placed = LatestWire.applying([clip.id: read], to: rows)
        #expect(placed.first?.id == clip.id && placed.first?.hasTime == true)
    }
}
