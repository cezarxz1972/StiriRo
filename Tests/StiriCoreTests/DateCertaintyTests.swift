import Foundation
import Testing
@testable import StiriCore

/// Date certainty (no fabricated "chiar acum"), results-page hygiene (Observator sidebar, glued
/// clocks, store badges) and the post-hydration relevance filter for person searches.
@Suite("Verified dates, listing hygiene and search relevance")
struct DateCertaintyTests {
    static func makeStore() throws -> ArticleStore {
        let url = TestFolder.root.appending(path: "stiri-dates-\(UUID().uuidString)/db.sqlite")
        return try ArticleStore(fileURL: url)
    }

    /// Observator `/articole-despre/marko+pavlovici/` as audited on 13 Dec 2026: one real result
    /// (no date printed on this card), then the "Ultimele știri" `latest-trending` widget whose
    /// anchors carry their time, an `<aside>`, and the footer `appstores` block.
    static let observatorTopicPage = """
    <html><body>
    <header class="site-header"><nav class="primary-nav"><a href="/cele-mai-noi-stiri-observator-antena-1/">Ultimele stiri</a></nav>
      <div class="menu-app-box"><a class="store-btn" href="https://play.google.com/store/apps/details?id=net.mready.observator">
      Acum pe <strong>Google Play</strong><img src="/templates/default/images-21/share-v2/play-store.png" alt="Logo Google Play"></a></div>
    </header>
    <main>
      <h1>Știri marko pavlovici</h1>
      <div class="list-articles">
        <div class="article-card">
          <a href="/exclusiv/in-misiune-cu-ambulanta-pe-tura-de-noapte-cazurile-sunt-diferite-612345.html">
            EXCLUSIV. În misiune cu ambulanța, pe tura de noapte: "Cazurile sunt diferite, nu știm la ce să ne așteptăm"</a>
          <p>Am petrecut o noapte alături de echipajele de pe ambulanță, într-o tură lungă și grea pentru toți.</p>
        </div>
      </div>
    </main>
    <div class="latest-trending">
      <div class="tab"><button class="tablinks active">Ultimele știri</button></div>
      <div id="latest" class="tabcontent widget-tabcontent-latest"><div class="widget-tabcontent-latest-wrap">
        <a href="/economic/cristian-busoi-a-depus-juramantul-ca-ministru-al-energiei-ce-masuri-promite-675401.html">
          <span>Cristian Bușoi a depus jurământul ca ministru al Energiei. Ce măsuri promite pentru facturile românilor 21:37</span></a>
        <a href="/lifestyle/chefi-la-cutite-2026-schimbul-de-concurenti-a-rupt-prietenia-675399.html">
          <div class="d-flex"><span>21:07</span></div><span>Chefi la cuţite 2026. Schimbul de concurenţi a rupt prietenia între chef Sautner şi chef Orlando</span></a>
        <a href="/extern/proteste-in-serbia-studentii-ies-din-nou-in-strada-675398.html">
          <span>Proteste uriașe în Belgrad. Studenții ies din nou în stradă în Serbia 20:07</span></a>
      </div></div>
    </div>
    <aside><a href="/social/ministerul-sanatatii-pregateste-schimbari-pentru-pacienti-675400.html">Schimbare pentru pacienții care caută medicamente în zeci de farmacii</a></aside>
    <footer class="new-design__footer"><div class="appstores">
      <a href="https://appgallery.huawei.com/#/app/C102501555" title="App Gallery"><img src="/templates/default/images/appstores/huawei.svg" alt="App Gallery"></a>
      <a href="https://play.google.com/store/apps/details?id=net.mready.observator" title="Google Play"><img src="/templates/default/images/appstores/google.png" alt="Google Play" width="180" height="54"></a>
    </div><nav class="utilities"><a href="/termeni-si-conditii.html">Termeni si conditii</a></nav>
    <p>Copyright © 2026 Antena TV Group. Toate drepturile rezervate. Conținutul acestui site nu poate fi reprodus fără acordul scris al publisherului, conform legislației în vigoare privind drepturile de autor și drepturile conexe.</p>
    </footer>
    </body></html>
    """

    // MARK: No fake "chiar acum"

    @Test("A listing card without a date is unknown, never a verified now")
    func undatedCardIsUnknown() throws {
        let now = Date(timeIntervalSince1970: 1_797_200_000)
        let articles = ArchiveSearchProvider.parse(Data(Self.observatorTopicPage.utf8), format: .html, source: .observator, now: now)
        let article = try #require(articles.first)
        #expect(article.datePrecision == .unknown)
        #expect(!article.hasVerifiedDate)
        // A card that does print its date stays verified (minute precision).
        let dated = """
        <li><a href="https://observatornews.ro/social/restaurante-inchise-coronavirus-371949.html">Restaurantele ar putea rămâne închise din cauza infectărilor</a>
        <span class="date">pe 23.06.2020 la 23:15</span></li>
        """
        let verified = try #require(ArchiveSearchProvider.parse(Data(dated.utf8), format: .html, source: .observator, now: now).first)
        #expect(verified.hasVerifiedDate)
        #expect(verified.datePrecision == .minute)
        // RSS items without pubDate are unknown too.
        var item = RSSItem()
        item.title = "Titlu fără dată publicat de redacție pe site"
        item.link = "https://www.digi24.ro/stiri/actualitate/titlu-fara-data-3500001"
        let feed = try #require(FeedItemMapper.articles(from: [item], source: .digi24, now: now).first)
        #expect(feed.datePrecision == .unknown)
        #expect(feed.publishedAt == now) // sort key only
    }

    @Test("Legacy cached JSON without datePrecision still decodes and counts as a real date")
    func legacyDecoding() throws {
        let article = Article(id: "https://hotnews.ro/a-1", source: .hotnews, title: "Titlu vechi din cache pentru test",
                              summary: "", url: URL(string: "https://hotnews.ro/a-1")!, imageURL: nil,
                              publishedAt: Date(timeIntervalSince1970: 1_700_000_000), category: .actualitate,
                              rawCategory: nil, isNoise: false)
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(article)) as? [String: Any])
        #expect(object["datePrecision"] as? String == "second")
        object["datePrecision"] = nil
        let legacy = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(Article.self, from: legacy)
        #expect(decoded.datePrecision == nil)
        #expect(decoded.hasVerifiedDate)
        #expect(decoded.effectiveDatePrecision == .second)
    }

    @Test("Hydration fills JSON-LD date and author, persisting both to SQLite and articles_fts")
    func hydrationPersistsDateAndAuthor() async throws {
        let now = Date(timeIntervalSince1970: 1_797_200_000)
        let listed = try #require(ArchiveSearchProvider.parse(Data(Self.observatorTopicPage.utf8), format: .html, source: .observator, now: now).first)
        let page = """
        <html><head><meta property="og:title" content="În misiune cu ambulanța, pe tura de noapte">
        <script type="application/ld+json">{"@type":"NewsArticle","datePublished":"2026-05-17T20:25:41+03:00",
        "author":[{"@type":"Person","name":"Marko Pavlovici"}],"articleBody":"Reportaj de Marko Pavlovici."}</script></head>
        <body><article><p>Reportaj.</p></article></body></html>
        """
        let client = StubClient([(listed.url.absoluteString, 200, page)])
        let hydrator = ArticleHydrator(client: client)
        let collected = Collected()
        await hydrator.hydrate([listed], authors: true, relevance: SearchQuery(text: "Marko Pavlovici")) { result in
            await collected.add(result)
        }
        let result = try #require(await collected.items.first)
        #expect(result.mentionsQuery == true)
        #expect(result.article.hasVerifiedDate)
        #expect(result.article.datePrecision == .second)
        #expect(result.article.author == "Marko Pavlovici")
        let expected = try #require(RomanianDateParser.parse("2026-05-17T20:25:41+03:00"))
        #expect(result.article.publishedAt == expected.date)

        let store = try Self.makeStore()
        await store.storeArchive([listed])
        #expect(await store.storedDate(id: listed.id)?.precision == .unknown)
        await store.storeHydrated([result.article], pageAuthors: [listed.id: result.pageAuthor])
        let stored = try #require(await store.storedDate(id: listed.id))
        #expect(stored.precision == .second)
        #expect(stored.date == expected.date)
        #expect(await store._ftsAuthorIDs("Marko Pavlovici") == [listed.id])
        #expect(await store.authorLookup(ids: [listed.id])[listed.id] == .some("Marko Pavlovici"))

        // Finding the same card again (no date) never un-verifies the stored date.
        await store.storeArchive([listed])
        #expect(await store.storedDate(id: listed.id)?.precision == .second)
        let hit = try #require(await store.searchLocal(SearchQuery(text: "Marko Pavlovici", mode: .author)).first)
        #expect(hit.hasVerifiedDate)
        #expect(hit.publishedAt == expected.date)
    }

    @Test("Reader write-back verifies an unknown date in the index and the feed cache")
    func readerWriteBack() async throws {
        let store = try Self.makeStore()
        let url = URL(string: "https://www.digi24.ro/stiri/actualitate/titlu-fara-data-3500001")!
        let found = Date(timeIntervalSince1970: 1_797_200_000)
        let article = Article(id: URLCanonicalizer.canonical(url), source: .digi24, title: "Titlu fără dată publicat de redacție",
                              summary: "", url: url, imageURL: nil, publishedAt: found, category: .actualitate,
                              rawCategory: nil, isNoise: false, datePrecision: .unknown)
        await store.upsert([article])
        let real = Date(timeIntervalSince1970: 1_797_180_000)
        let updated = await store.recordPageFacts(for: article, publishedAt: VerifiedDate(date: real, precision: .second), author: "Ion Popescu")
        #expect(updated.hasVerifiedDate)
        #expect(await store.storedDate(id: article.id)?.date == real)
        let cached = try #require(await store.cachedArticles(now: found).first { $0.id == article.id })
        #expect(cached.publishedAt == real)
        #expect(cached.hasVerifiedDate)
        #expect(await store._ftsAuthorIDs("Ion Popescu") == [article.id])
    }

    @Test("Schema v5 marks legacy rows whose date was the moment they were found as unknown")
    func migrationMarksFabricatedDates() async throws {
        let store = try Self.makeStore()
        let url = URL(string: "https://observatornews.ro/social/stire-fara-data-675500.html")!
        let now = Date(timeIntervalSince1970: 1_797_200_000)
        var legacy = Article(id: URLCanonicalizer.canonical(url), source: .observator, title: "Știre veche găsită fără dată în listă",
                             summary: "", url: url, imageURL: nil, publishedAt: now, category: .actualitate,
                             rawCategory: nil, isNoise: false)
        legacy.datePrecision = nil
        let realURL = URL(string: "https://observatornews.ro/social/stire-cu-data-675501.html")!
        var real = Article(id: URLCanonicalizer.canonical(realURL), source: .observator, title: "Știre cu dată reală din feed",
                           summary: "", url: realURL, imageURL: nil, publishedAt: now.addingTimeInterval(-7200), category: .actualitate,
                           rawCategory: nil, isNoise: false)
        real.datePrecision = nil
        await store.indexMetadata([legacy, real], now: now)
        let fixed = await store._markFabricatedDates()
        #expect(fixed == 1)
        #expect(await store.storedDate(id: legacy.id)?.precision == .unknown)
        #expect(await store.storedDate(id: real.id)?.precision == .second)
    }

    // MARK: Observator sidebar, titles and thumbnails

    @Test("Observator topic page: only the main result, no sidebar, aside or footer links")
    func observatorSidebarIgnored() throws {
        let items = ArticleListingParser.items(html: Self.observatorTopicPage, source: .observator, mainRegionOnly: true)
        #expect(items.count == 1)
        let item = try #require(items.first)
        #expect(item.url.absoluteString.contains("in-misiune-cu-ambulanta"))
        #expect(item.title.hasPrefix("EXCLUSIV. În misiune cu ambulanța"))
        // The last result's span must not pick up the footer's Google Play badge.
        #expect(item.imageURL == nil)
        // Without scoping the widget would have leaked in (what the bug looked like).
        let unscoped = ArticleListingParser.items(html: Self.observatorTopicPage, source: .observator)
        #expect(unscoped.count > 1)
        let leaked = unscoped.first { $0.url.absoluteString.contains("cristian-busoi") }
        // Even unscoped, the glued clock is stripped from the headline.
        #expect(leaked?.title == "Cristian Bușoi a depus jurământul ca ministru al Energiei. Ce măsuri promite pentru facturile românilor")
    }

    @Test("Trailing and leading HH:mm stripped from anchor titles; real times in headlines kept")
    func titleClocks() {
        #expect(ListingTitle.clean("Cristian Bușoi a depus jurământul. Ce măsuri promite pentru facturile românilor 21:37")
                == "Cristian Bușoi a depus jurământul. Ce măsuri promite pentru facturile românilor")
        #expect(ListingTitle.clean("21:07 Chefi la cuţite 2026. Schimbul de concurenţi a rupt prietenia")
                == "Chefi la cuţite 2026. Schimbul de concurenţi a rupt prietenia")
        #expect(ListingTitle.clean("Ce se întâmplă în Serbia 20:07") == "Ce se întâmplă în Serbia")
        #expect(ListingTitle.clean("VIDEO Turiștii au intrat înăuntru 20:30") == "VIDEO Turiștii au intrat înăuntru")
        #expect(ListingTitle.clean("Meciul României începe la 21:30") == "Meciul României începe la 21:30")
        #expect(ListingTitle.clean("Program prelungit până la ora 22:00") == "Program prelungit până la ora 22:00")
    }

    @Test("Store badges, logos and placeholders are never thumbnails")
    func promoImagesRejected() throws {
        for bad in ["https://observatornews.ro/templates/default/images/appstores/google.png",
                    "https://observatornews.ro/templates/default/images-21/share-v2/play-store.png",
                    "https://observatornews.ro/templates/default/images-21/share-v2/apple-store.png",
                    "https://cdn.example.ro/img/get-it-on-google-play-badge.png",
                    "https://cdn.example.ro/img/huawei-appgallery.svg",
                    "https://cdn.example.ro/assets/logo-observator.png",
                    "https://cdn.example.ro/uploads/avatar/123.jpg",
                    "https://cdn.example.ro/img/placeholder.jpg",
                    "https://cdn.example.ro/img/icons/share.png",
                    "https://cdn.example.ro/img/sprite.png",
                    "https://stirileprotv.ro/build/stirileprotv26/static/Stirileprotv-og.png",
                    "https://hotnews.ro/wp-content/uploads/2024/06/1200x630.png"] {
            #expect(PromoImageFilter.isPromo(bad), "\(bad)")
        }
        for good in ["https://observatornews.ro/images/2026/05/17/ambulanta-tura-noapte-612345.jpg",
                     "https://s.iw.ro/gateway/g/ZmlsZVNvdXJjZT1odHRwJTNB/ambulanta.jpg",
                     "https://hotnews.ro/wp-content/uploads/2026/12/guvern-sedinta.jpg"] {
            #expect(!PromoImageFilter.isPromo(good), "\(good)")
        }
        // A card whose only <img> is a Google Play badge gets no thumbnail.
        let html = """
        <div><a href="/social/stire-cu-badge-de-aplicatie-in-card-675600.html">Știre cu un badge de aplicație lângă titlu</a>
        <img src="/templates/default/images/appstores/google.png" alt="Google Play" width="180" height="54"></div>
        """
        let images = HomepageImageParser.images(html: html, source: .observator)
        #expect(images.isEmpty)
        // Hydration replaces a badge picked up earlier with the page's real og:image.
        let url = URL(string: "https://observatornews.ro/social/stire-cu-badge-de-aplicatie-in-card-675600.html")!
        let article = Article(id: URLCanonicalizer.canonical(url), source: .observator, title: "Știre cu un badge de aplicație lângă titlu",
                              summary: "", url: url, imageURL: URL(string: "https://observatornews.ro/templates/default/images/appstores/google.png"),
                              publishedAt: .now, category: .actualitate, rawCategory: nil, isNoise: false)
        #expect(ArticleHydrator.needsHydration(article, authors: false))
        var metadata = PageMetadata()
        metadata.imageURL = URL(string: "https://observatornews.ro/images/2026/05/17/stire-675600.jpg")
        #expect(ArticleHydrator.apply(metadata, to: article).imageURL == metadata.imageURL)
    }

    // MARK: Relevance

    @Test("Searching Marko Pavlovici keeps his article and evicts a sidebar story by Denisa Gheorghe")
    func relevanceFilter() throws {
        let query = SearchQuery(text: "Marko Pavlovici")
        let base = URL(string: "https://observatornews.ro/")!
        func listed(_ path: String, _ title: String) -> Article {
            let url = URL(string: path, relativeTo: base)!.absoluteURL
            return Article(id: URLCanonicalizer.canonical(url), source: .observator, title: title, summary: "", url: url,
                           imageURL: nil, publishedAt: .now, category: .actualitate, rawCategory: nil, isNoise: false,
                           datePrecision: .unknown)
        }
        let his = listed("/exclusiv/in-misiune-cu-ambulanta-pe-tura-de-noapte-612345.html",
                         "EXCLUSIV. În misiune cu ambulanța, pe tura de noapte")
        let hisPage = """
        <html><head><script type="application/ld+json">{"@type":"NewsArticle","datePublished":"2026-05-17T20:25:00+03:00",
        "author":{"@type":"Person","name":"Marko Pavlovici"}}</script></head><body><article><p>Echipajele lucrează toată noaptea.</p></article></body></html>
        """
        let kept = ArticleHydrator.result(html: hisPage, for: his, relevance: query)
        #expect(kept.mentionsQuery == true)
        #expect(kept.article.author == "Marko Pavlovici")

        // Mentioned in the body only (not the byline): still relevant.
        let quoted = listed("/social/medicii-de-pe-ambulanta-povestesc-noptile-612346.html", "Medicii de pe ambulanță povestesc nopțile grele")
        let quotedPage = """
        <html><head><script type="application/ld+json">{"@type":"NewsArticle","author":{"@type":"Person","name":"Ana Ionescu"}}</script></head>
        <body><article><p>Reportajul realizat de Marko Pavlovici a arătat cât de grele sunt nopțile.</p></article></body></html>
        """
        #expect(ArticleHydrator.result(html: quotedPage, for: quoted, relevance: query).mentionsQuery == true)

        // Sidebar junk: another author, and only the page's own "Ultimele știri" widget names him.
        let junk = listed("/economic/cristian-busoi-a-depus-juramantul-675401.html", "Cristian Bușoi a depus jurământul ca ministru al Energiei")
        let junkPage = """
        <html><head><script type="application/ld+json">{"@type":"NewsArticle","datePublished":"2026-12-13T21:37:00+02:00",
        "author":{"@type":"Person","name":"Denisa Gheorghe"}}</script></head>
        <body><article><p>Noul ministru a prezentat măsurile pentru facturi.</p></article>
        <div class="latest-trending"><a href="/exclusiv/x-612345.html">Reportaj Marko Pavlovici pe ambulanță</a></div></body></html>
        """
        let evicted = ArticleHydrator.result(html: junkPage, for: junk, relevance: query)
        #expect(evicted.article.author == "Denisa Gheorghe")
        #expect(evicted.mentionsQuery == false)

        // Author mode: only the byline counts.
        let authorMode = SearchQuery(text: "Marko Pavlovici", mode: .author)
        #expect(ArticleHydrator.result(html: quotedPage, for: quoted, relevance: authorMode).mentionsQuery == false)
        #expect(ArticleHydrator.result(html: hisPage, for: his, relevance: authorMode).mentionsQuery == true)
    }

    @Test("Hydrator reads every given row with a relevance query, 4 at once, once per query")
    func hydratesAllRows() async throws {
        let rows: [Article] = (0..<12).map { index in
            let url = URL(string: "https://observatornews.ro/social/stire-numarul-\(index)-cu-titlu-lung-\(700_000 + index).html")!
            return Article(id: URLCanonicalizer.canonical(url), source: .observator, title: "Știre numărul \(index) cu un titlu lung",
                           summary: "", url: url, imageURL: nil, publishedAt: .now, category: .actualitate, rawCategory: nil,
                           isNoise: false, author: "Redacția", datePrecision: .unknown)
        }
        let page = #"<html><head><script type="application/ld+json">{"@type":"NewsArticle","datePublished":"2026-12-13T10:00:00+02:00","author":{"@type":"Person","name":"Marko Pavlovici"}}</script></head><body></body></html>"#
        let client = StubClient([("https://observatornews.ro/social/", 200, page)])
        let hydrator = ArticleHydrator(client: client)
        let collected = Collected()
        await hydrator.hydrate(rows, relevance: SearchQuery(text: "Marko Pavlovici")) { await collected.add($0) }
        #expect(await collected.items.count == 12)
        for item in await collected.items {
            #expect(item.article.hasVerifiedDate)
            #expect(item.mentionsQuery == true, "\(item.article.author ?? "-")")
        }
        // Same query again: nothing re-fetched.
        await hydrator.hydrate(rows, relevance: SearchQuery(text: "Marko Pavlovici")) { await collected.add($0) }
        #expect(await collected.items.count == 12)
    }

    @Test("Unknown dates never land on a calendar day; day estimates take the page's exact time")
    func dayFilterAndPrecision() throws {
        let url = URL(string: "https://observatornews.ro/social/stire-fara-data-675700.html")!
        let now = Date.now
        let unknown = Article(id: URLCanonicalizer.canonical(url), source: .observator, title: "Știre fără dată în listă",
                              summary: "", url: url, imageURL: nil, publishedAt: now, category: .actualitate, rawCategory: nil,
                              isNoise: false, datePrecision: .unknown)
        #expect(DateArchiveProvider.filter([unknown], to: CalendarDay(containing: now)).isEmpty)

        let day = try #require(RomanianDateParser.parse("2026-12-13"))
        var estimate = unknown
        estimate.publishedAt = day.date
        estimate.datePrecision = .day
        var metadata = PageMetadata()
        metadata.publishedAt = RomanianDateParser.date(from: "2026-12-13T21:37:12+02:00")
        metadata.publishedPrecision = .second
        let exact = ArticleHydrator.apply(metadata, to: estimate)
        #expect(exact.datePrecision == .second)
        #expect(exact.publishedAt == metadata.publishedAt)
        #expect(PageMetadataParser.precision(of: "2026-12-13T21:37") == .minute)
        #expect(PageMetadataParser.precision(of: "2026-12-13") == .day)
    }
}

/// Collects hydration results across concurrent callbacks.
actor Collected {
    var items: [HydrationResult] = []
    func add(_ result: HydrationResult) { items.append(result) }
}

extension ArticleStore {
    func _markFabricatedDates() -> Int {
        (try? Self.markFabricatedDates(db)) ?? -1
    }
}
