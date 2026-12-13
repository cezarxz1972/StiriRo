import Foundation
import Testing
@testable import StiriCore

/// Serves canned responses by exact URL or URL prefix; anything else is a 404.
struct StubClient: HTTPFetching {
    var routes: [(prefix: String, status: Int, body: Data)]

    init(_ routes: [(String, Int, String)]) {
        self.routes = routes.map { ($0.0, $0.1, Data($0.2.utf8)) }
    }

    init(dataRoutes: [(String, Int, Data)]) {
        self.routes = dataRoutes.map { ($0.0, $0.1, $0.2) }
    }

    func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
        let string = url.absoluteString
        let match = routes.first { $0.prefix == string } ?? routes.first { string.hasPrefix($0.prefix) }
        guard let match else { throw HTTPClient.HTTPError.status(404) }
        guard (200..<300).contains(match.status) else { throw HTTPClient.HTTPError.status(match.status) }
        return .data(match.body, HTTPValidators())
    }
}

@Suite("Source fallbacks and health")
struct SourceFallbackTests {
    /// A homepage rebuilt by a redesign: no article links the site-specific parsers recognise,
    /// only the JSON-LD `ItemList` that search engines read.
    static let changedHomepage = """
    <html><head><script type="application/ld+json">
    {"@context":"https://schema.org","@type":"ItemList","itemListElement":[
      {"@type":"ListItem","position":1,"url":"https://www.digi24.ro/stiri/actualitate/guvernul-a-aprobat-bugetul-pe-anul-viitor-4079001","name":"Guvernul a aprobat bugetul pe anul viitor"},
      {"@type":"ListItem","position":2,"url":"https://www.digi24.ro/stiri/externe/summitul-ue-se-incheie-fara-acord-pe-tema-energiei-4079002","name":"Summitul UE se încheie fără acord pe tema energiei"},
      {"@type":"ListItem","position":3,"url":"https://www.digi24.ro/stiri/sport/romania-castiga-meciul-decisiv-de-la-cluj-4079003","name":"România câștigă meciul decisiv de la Cluj"}
    ]}</script></head><body>
    <div data-v="app"></div>
    <a href="https://www.facebook.com/digi24">Urmărește-ne pe Facebook pentru știri</a>
    </body></html>
    """

    @Test("Chain: primary 404 falls back to the secondary step and records Fallback health")
    func chain() async throws {
        let client = StubClient([("https://a.ro/secondary", 200, "ok")])
        let steps: [FallbackStep<String>] = [
            FallbackStep("Primar", .url(try #require(URL(string: "https://a.ro/primary"))), strategy: .primary) { _ in ["nu"] },
            FallbackStep("Secundar", .url(try #require(URL(string: "https://a.ro/secondary"))), strategy: .fallback) { data in
                [String(decoding: data, as: UTF8.self)]
            },
        ]
        let result = await FallbackChain.run(source: .digi24, channel: .feed, steps: steps, client: client)
        #expect(result.items == ["ok"])
        #expect(result.health.strategy == .fallback)
        #expect(result.health.endpoint == "Secundar")
        #expect(result.health.httpStatus == 200)
        #expect(result.health.error?.contains("HTTP 404") == true)
        #expect(result.health.level == .degraded)

        let dead = await FallbackChain.run(source: .digi24, channel: .feed, steps: steps, client: StubClient([("https://a.ro/primary", 503, "")]))
        #expect(dead.items.isEmpty)
        #expect(dead.health.level == .down)
        #expect(dead.health.httpStatus == 503 || dead.health.httpStatus == 404)
    }

    @Test("Feed: RSS 404 → homepage listing parser (Fallback)")
    func feedFallsBackToHomepage() async throws {
        let home = try Fixture.data("home_digi.html")
        let client = StubClient(dataRoutes: [("https://www.digi24.ro", 200, home)])
        let tracker = SourceHealthTracker()
        let snapshot = await FeedService(client: client, health: tracker).refresh(validators: [:], sources: [.digi24])
        guard case .fresh(let articles) = snapshot.results[.digi24] else {
            Issue.record("expected fresh articles, got \(String(describing: snapshot.results[.digi24]))")
            return
        }
        #expect(articles.count >= 10)
        let health = try #require(await tracker.snapshot(.digi24, .feed))
        #expect(health.strategy == .fallback)
        #expect(health.endpoint == "Pagina principală")
        #expect(health.error?.contains("RSS") == true)
        #expect(health.itemCount == articles.count)
    }

    @Test("Feed: RSS 500 and changed homepage HTML → generic <article> parser (Generic)")
    func feedFallsBackToGenericParser() async throws {
        let client = StubClient([("https://www.digi24.ro/rss", 500, ""), ("https://www.digi24.ro", 200, Self.changedHomepage)])
        let tracker = SourceHealthTracker()
        let snapshot = await FeedService(client: client, health: tracker).refresh(validators: [:], sources: [.digi24])
        guard case .fresh(let articles) = snapshot.results[.digi24] else {
            Issue.record("expected fresh articles")
            return
        }
        #expect(Set(articles.map(\.title)) == [
            "Guvernul a aprobat bugetul pe anul viitor",
            "Summitul UE se încheie fără acord pe tema energiei",
            "România câștigă meciul decisiv de la Cluj",
        ])
        #expect(articles.allSatisfy { $0.url.host() == "www.digi24.ro" })
        let health = try #require(snapshot.health[.digi24])
        #expect(health.strategy == .generic)
        #expect(health.level == .degraded)
        #expect(await tracker.snapshot(.digi24, .feed) == health)
    }

    @Test("Feed: HotNews RSS 503 → WordPress REST (Fallback); healthy RSS stays Primar")
    func hotnewsRest() async throws {
        let json = """
        [{"date":"2026-12-13T09:00:00","date_gmt":"2026-12-13T07:00:00","link":"https://hotnews.ro/guvernul-a-aprobat-bugetul-2276999",
          "title":{"rendered":"Guvernul a aprobat bugetul pentru 2027"},"excerpt":{"rendered":"<p>Rezumat</p>"}}]
        """
        let client = StubClient([
            ("https://hotnews.ro/feed", 503, ""),
            ("https://hotnews.ro/wp-json/wp/v2/posts", 200, json),
            ("https://www.digi24.ro/rss", 200, String(decoding: try Fixture.data("feed_digi.xml"), as: UTF8.self)),
        ])
        let tracker = SourceHealthTracker()
        let snapshot = await FeedService(client: client, health: tracker).refresh(validators: [:], sources: [.hotnews, .digi24])
        let hot = try #require(snapshot.health[.hotnews])
        #expect(hot.strategy == .fallback)
        #expect(hot.endpoint == "WordPress REST")
        #expect(hot.itemCount == 1)
        #expect(hot.error?.contains("503") == true)
        let digi = try #require(snapshot.health[.digi24])
        #expect(digi.strategy == .primary)
        #expect(digi.level == .healthy)
        #expect(digi.error == nil)

        let reports = await tracker.reports()
        #expect(reports.count == NewsSource.allCases.count)
        #expect(reports.first { $0.source == .hotnews }?.level == .degraded)
        #expect(reports.first { $0.source == .observator }?.level == nil)
    }

    @Test("Agerpres: broken homepage → red, never throws or blocks")
    func agerpresDown() async throws {
        let tracker = SourceHealthTracker()
        let snapshot = await FeedService(client: StubClient([]), health: tracker).refresh(validators: [:], sources: [.agerpres])
        guard case .failed = snapshot.results[.agerpres] else {
            Issue.record("expected failure")
            return
        }
        let health = try #require(await tracker.snapshot(.agerpres, .feed))
        #expect(health.level == .down)
        #expect(health.httpStatus == 404)
    }

    @Test("Latest: RSS 404 keeps the listing layer (Fallback); both layers down → generic homepage parser")
    func latestFallbacks() async throws {
        let tracker = SourceHealthTracker()
        let home = try Fixture.data("home_digi.html")
        let listingOnly = StubClient(dataRoutes: [("https://www.digi24.ro", 200, home)])
        let items = await LatestWireService.fetch(source: .digi24, client: listingOnly, health: tracker)
        #expect(items?.isEmpty == false)
        let listing = try #require(await tracker.snapshot(.digi24, .latest))
        #expect(listing.strategy == .fallback)
        #expect(listing.error?.contains("RSS") == true)

        // ProTV: RSS 500, "ultimele știri" 404, homepage markup changed → generic parser.
        let protvHome = """
        <html><body><article><h2><a href="https://stirileprotv.ro/stiri/actualitate/ninsori-abundente-in-toata-tara-anunta-anm.html">Ninsori abundente în toată țara, anunță ANM</a></h2></article></body></html>
        """
        let changed = StubClient([("https://rss.stirileprotv.ro/", 500, ""), ("https://stirileprotv.ro", 200, protvHome),
                                  ("https://stirileprotv.ro/ultimele-stiri/", 404, "")])
        let generic = await LatestWireService.fetch(source: .protv, client: changed, health: tracker)
        #expect(generic?.map(\.article.title) == ["Ninsori abundente în toată țara, anunță ANM"])
        #expect(await tracker.snapshot(.protv, .latest)?.strategy == .generic)
    }

    @Test("Archive: primary route fails → secondary route / generic parser, query-filtered")
    func archiveFallbacks() async throws {
        // HotNews REST 403 → WordPress HTML search; markup unknown → generic parser.
        let results = """
        <html><body>
        <article><h2><a href="https://hotnews.ro/bugetul-pe-2027-a-fost-adoptat-de-parlament-2277001">Bugetul pe 2027 a fost adoptat de Parlament</a></h2></article>
        <article><h2><a href="https://hotnews.ro/vremea-se-raceste-in-weekend-2277002">Vremea se răcește în weekend în toată țara</a></h2></article>
        </body></html>
        """
        let client = StubClient([("https://hotnews.ro/wp-json/", 403, ""), ("https://hotnews.ro/?s=buget", 200, results)])
        let outcome = await ArchiveSearchService.fetchReporting(source: .hotnews, query: "buget", page: 1, client: client)
        let titles = outcome.articles?.map(\.title) ?? []
        #expect(titles.contains("Bugetul pe 2027 a fost adoptat de Parlament"))
        #expect(outcome.health.strategy != .primary)
        #expect(outcome.health.error?.contains("403") == true)

        // Every route down → nil (shown as a subtle failed outlet) with red health.
        let down = await ArchiveSearchService.fetchReporting(source: .digi24, query: "buget", page: 1, client: StubClient([]))
        #expect(down.articles == nil)
        #expect(down.health.level == .down)

        // A search that genuinely finds nothing is not an outage.
        let empty = await ArchiveSearchService.fetchReporting(
            source: .hotnews, query: "zzzz", page: 1, client: StubClient([("https://hotnews.ro/wp-json/", 200, "[]"), ("https://hotnews.ro/?s=", 200, "<html></html>")]))
        #expect(empty.articles == [])
        #expect(empty.health.level != .down)

        // The service records archive health passively.
        let tracker = SourceHealthTracker()
        let service = ArchiveSearchService(client: client, health: tracker)
        _ = await service.search(SearchQuery(text: "buget", sources: [.hotnews]), page: 1)
        #expect(await tracker.snapshot(.hotnews, .archive)?.strategy != .primary)
    }

    @Test("Generic parser: JSON-LD ItemList, same-site article links only")
    func genericParser() {
        let html = """
        <html><head><script type="application/ld+json">
        {"@context":"https://schema.org","@type":"ItemList","itemListElement":[
          {"@type":"ListItem","position":1,"url":"https://observatornews.ro/politica/parlamentul-a-votat-legea-pensiilor-speciale-680001.html","name":"Parlamentul a votat legea pensiilor speciale"},
          {"@type":"ListItem","position":2,"item":{"@type":"NewsArticle","url":"https://observatornews.ro/extern/alegeri-anticipate-in-bulgaria-680002.html","headline":"Alegeri anticipate în Bulgaria","datePublished":"2026-12-13T08:00:00+02:00"}},
          {"@type":"ListItem","position":3,"url":"https://other.ro/stire-straina-de-pe-alt-site-1234567.html","name":"Știre de pe alt site care nu e Observator"}
        ]}</script></head><body>
        <a href="https://observatornews.ro/autor/ion-popescu-de-la-observator">Ion Popescu, autor la Observator News</a>
        </body></html>
        """
        let articles = GenericListingParser.articles(html: html, source: .observator)
        #expect(articles.map(\.title) == ["Parlamentul a votat legea pensiilor speciale", "Alegeri anticipate în Bulgaria"])
        #expect(articles.allSatisfy { $0.source == .observator })
    }

    @Test("Video fallbacks: Observator web mode is player-safe; Safari opens article or an unsigned direct file")
    func videoFallback() throws {
        #expect(VideoFallback.blocking(for: .observator, hasVideo: true) == .playerSafe)
        #expect(VideoFallback.blocking(for: .observator, hasVideo: false) == .full)
        #expect(VideoFallback.blocking(for: .digi24, hasVideo: true) == .full)

        let article = try #require(URL(string: "https://www.digi24.ro/stiri/actualitate/x-4077061"))
        let mp4 = ArticleVideo(kind: .stream, url: try #require(URL(string: "https://v.digi24.ro/2026/12/clip/720p.mp4")))
        let targets = VideoFallback.browserTargets(video: mp4, articleURL: article)
        #expect(targets.primary == article)
        #expect(targets.directVideo == mp4.url)

        let signed = ArticleVideo(kind: .stream, url: try #require(URL(string: "https://cdn.ro/a.m3u8?token=abc&expires=1")))
        #expect(VideoFallback.browserTargets(video: signed, articleURL: article).directVideo == nil)
        let embed = ArticleVideo(kind: .embed, url: try #require(URL(string: "https://www.youtube.com/embed/abc")))
        #expect(VideoFallback.browserTargets(video: embed, articleURL: article).directVideo == nil)
        #expect(VideoFallback.cleanWebURL(articleURL: article) == article)
        #expect(VideoFallback.Status.blocked.label == "Blocat de site sau de rețea")
        #expect(VideoFallback.Status.buffering.isProblem)
    }
}
