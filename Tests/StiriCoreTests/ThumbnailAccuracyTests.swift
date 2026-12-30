import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import StiriCore

/// 30 December 2026: HotNews's story about Adrian Solomon showed the island of the story about holidays in
/// the Maldives. The homepage prints the picture of a card before its link, and the next card's
/// picture was taken for it.
@Suite("Every card shows its own picture")
struct ThumbnailAccuracyTests {
    static let solomon = "https://hotnews.ro/adrian-solomon-dupa-ce-simion-i-a-spus-ca-s-a-ingrasat-ca-un-porc-2445792"
    static let maldives = "https://hotnews.ro/de-revelion-s-au-dublat-rezervarile-turistilor-romani-in-maldive-2445448"
    static let sleep = "https://hotnews.ro/sase-semne-legate-de-somn-care-ar-putea-indica-o-depresie-2444859"
    static let uploads = "https://hotnews.ro/wp-content/uploads/2026/12"
    static let podium = "\(uploads)/ID113872-INQUAM-PHOTOS-GEORGE-CALIN-e1798638923704.jpg"
    static let island = "\(uploads)/edit-shutterstock_2633423423.jpg"

    static func article(_ url: String, image: String?, source: NewsSource = .hotnews, title: String = "Adrian Solomon, după ce Simion i-a spus că s-a îngrășat",
                        published: Date = .now) -> Article {
        let url = URL(string: url)!
        return Article(id: URLCanonicalizer.canonical(url), source: source, title: title, summary: "Rezumat", url: url,
                       imageURL: image.flatMap(URL.init(string:)), publishedAt: published, category: .actualitate, rawCategory: nil, isNoise: false)
    }

    static func page(image: String) -> String {
        let paragraph = "<p>" + Array(repeating: "Deputatul a reacționat miercuri la tribuna Camerei Deputaților.", count: 12).joined(separator: " ") + "</p>"
        return """
            <html><head><meta property="og:title" content="Adrian Solomon, după ce Simion i-a spus că s-a îngrășat">
            <meta property="og:image" content="\(image)"></head><body><article><h1>Adrian Solomon</h1>
            <div class="entry-content">\(paragraph)\(paragraph)\(paragraph)</div></article></body></html>
            """
    }

    private static func temporaryFile() -> URL { URL.temporaryDirectory.appending(path: "poze-\(UUID().uuidString).sqlite") }

    // MARK: Cache

    @Test("Two addresses that end in the same file name never share a cached picture")
    func cacheKeys() throws {
        let addresses = ["https://hotnews.ro/a/image.jpg", "https://hotnews.ro/b/image.jpg", "https://digi24.ro/a/image.jpg",
                         "https://hotnews.ro/a/image.jpg?w=300", "https://hotnews.ro/a/image.jpg?w=1024"]
        let urls = try addresses.map { try #require(URL(string: $0)) }
        #expect(Set(urls.map { ImageCacheKey.memory($0, pixels: 640) }).count == urls.count)
        #if canImport(CryptoKit)
        #expect(Set(urls.map(DiskImageCache.fileName)).count == urls.count)
        #endif
    }

    @Test("A view handed another address shows nothing of the old one, not even when it arrives late")
    func slot() {
        var slot = PictureSlot<String, Int>()
        slot.fill(1, for: "a")
        #expect(slot.picture(for: "a") == 1)
        #expect(slot.picture(for: "b") == nil)
        slot.fill(2, for: "b")
        #expect(slot.picture(for: "b") == 2)
        // The old download ends after the view moved on.
        slot.fill(1, for: "a")
        #expect(slot.picture(for: "b") == nil)
        slot.clear()
        #expect(slot.picture(for: "a") == nil)
    }

    // MARK: Homepage cards

    /// The markup of hotnews.ro on 30 December 2026: picture, invisible link, headline.
    private func pictureFirst(_ url: String, image: String?) -> String {
        """
        <article class="article"><div class="figure-stack">\(image.map { "<img width=\"1024\" height=\"682\" src=\"\($0)?w=1024\" alt=\"\">" } ?? "")</div>
        <a href="\(url)" aria-hidden="true">Un titlu destul de lung pentru știre</a>
        <div><a href="https://hotnews.ro/c/actualitate">Actualitate</a><h2><a href="\(url)">Un titlu destul de lung pentru știre</a></h2></div></article>
        """
    }

    private func images(_ html: String, _ source: NewsSource = .hotnews) -> [String: String] {
        HomepageImageParser.images(html: html, source: source).mapValues { $0.path() }
    }

    private func slug(_ url: String) -> String { URLCanonicalizer.slug(of: URL(string: url)!) }
    private func path(_ url: String) -> String { URL(string: url)!.path() }

    @Test("Picture before the link: the politician keeps the podium, the travel story its island")
    func pictureBeforeLink() {
        let html = "<html><body><div>" + pictureFirst(Self.solomon, image: Self.podium) + pictureFirst(Self.maldives, image: Self.island) + "</div></body></html>"
        #expect(images(html) == [slug(Self.solomon): path(Self.podium), slug(Self.maldives): path(Self.island)])
    }

    @Test("A card without a picture stays without one: the neighbour's is not borrowed", arguments: [true, false])
    func noBleed(isListItem: Bool) {
        let bare = isListItem ? "<ul><li><a href=\"\(Self.solomon)\">Un titlu destul de lung pentru știre</a><li><a href=\"\(Self.sleep)\">Alt titlu destul de lung</a></ul>"
            : pictureFirst(Self.solomon, image: nil)
        let html = "<html><body><div>" + bare + pictureFirst(Self.maldives, image: Self.island) + "</div></body></html>"
        #expect(images(html) == [slug(Self.maldives): path(Self.island)])
    }

    @Test("Picture after the link, in a link around the whole card, or as a background")
    func otherLayouts() {
        let after = "<div class=\"card\"><h3><a href=\"\(Self.solomon)\">Un titlu destul de lung</a></h3><img src=\"\(Self.podium)\"></div>"
        let around = "<div><a href=\"\(Self.maldives)\"><div><div><img src=\"\(Self.island)\" alt=\"Filmul \"Insula\"\"></div><h3>Un titlu destul de lung</h3></div></a></div>"
        let background = "<div class=\"card\"><div style=\"background-image: url('\(Self.uploads)/somn.jpg')\"></div><h3><a href=\"\(Self.sleep)\">Un titlu destul de lung</a></h3></div>"
        let expected = [slug(Self.solomon): path(Self.podium), slug(Self.maldives): path(Self.island), slug(Self.sleep): path("\(Self.uploads)/somn.jpg")]
        for order in [[after, around, background], [background, around, after], [around, after, background]] {
            #expect(images("<html><body><section>" + order.joined() + "</section></body></html>") == expected)
        }
    }

    @Test("Promos, sections, untitled strips and logos next to a bare card are nobody's picture")
    func foreignPictures() {
        let strangers = [
            "<a href=\"https://reclama.ro/oferta\"><img src=\"\(Self.uploads)/oferta.jpg\"></a>",
            "<aside><img src=\"\(Self.uploads)/lateral.jpg\"></aside>",
            "<div><img src=\"\(Self.uploads)/promo.jpg\"><h3>Abonează-te la newsletter</h3></div>",
            "<img src=\"https://hotnews.ro/assets/logo.png\">",
            "<script>var x = '<img src=\"\(Self.uploads)/script.jpg\">'</script><!-- <img src=\"\(Self.uploads)/comentariu.jpg\"> -->",
        ]
        for stranger in strangers {
            let html = "<html><body><div>\(stranger)<div><h3><a href=\"\(Self.solomon)\">Un titlu destul de lung</a></h3></div></div></body></html>"
            #expect(images(html).isEmpty, "\(stranger)")
        }
        // Two stories in one block: nobody can say whose the picture is.
        let shared = "<html><body><div><img src=\"\(Self.island)\"><a href=\"\(Self.solomon)\">Un titlu destul de lung</a><a href=\"\(Self.maldives)\">Alt titlu destul de lung</a></div></body></html>"
        #expect(images(shared).isEmpty)
    }

    @Test("Generic parser: an article card does not take the picture of a card inside it")
    func genericCards() {
        let html = """
            <html><body><article><h2><a href="\(Self.solomon)">Adrian Solomon îi răspunde lui George Simion</a></h2>
            <article><img src="\(Self.island)"><h3><a href="\(Self.maldives)">Rezervările în Maldive s-au dublat de Revelion</a></h3></article></article></body></html>
            """
        let articles = GenericListingParser.articles(html: html, source: .hotnews)
        #expect(articles.first { $0.slug == slug(Self.solomon) }?.imageURL == nil)
        #expect(articles.first { $0.slug == slug(Self.maldives) }?.imageURL?.absoluteString == Self.island)
    }

    // MARK: Feeds and pages

    @Test("RSS: a picture stays with its own item")
    func rssItems() throws {
        let xml = """
            <rss xmlns:media="http://search.yahoo.com/mrss/"><channel>
            <item><title>Prima știre din flux</title><link>https://www.digi24.ro/stiri/prima-4077061</link></item>
            <item><title>A doua știre din flux</title><link>https://www.digi24.ro/stiri/a-doua-4077062</link><media:content url="https://c.ro/doi/image.jpg" width="900"/></item>
            <item><title>A treia știre din flux</title><link>https://www.digi24.ro/stiri/a-treia-4077063</link><enclosure url="https://c.ro/trei/image.jpg" type="image/jpeg"/></item>
            <item><title>A patra știre din flux</title><link>https://www.digi24.ro/stiri/a-patra-4077064</link></item>
            </channel></rss>
            """
        let articles = FeedItemMapper.articles(from: try RSSParser.parse(Data(xml.utf8)), source: .digi24)
        #expect(articles.map { $0.imageURL?.absoluteString } == [nil, "https://c.ro/doi/image.jpg", "https://c.ro/trei/image.jpg", nil])
    }

    @Test("HotNews feed: the featured image of the API wins over the homepage, which only fills in", arguments: [true, false])
    func featuredImages(apiAnswers: Bool) async throws {
        let feed = """
            <rss><channel><item><title>Adrian Solomon îi răspunde lui George Simion</title><link>\(Self.solomon)</link><pubDate>Wed, 30 Dec 2026 13:57:41 +0000</pubDate></item></channel></rss>
            """
        let homepage = "<html><body>" + pictureFirst(Self.solomon, image: "\(Self.uploads)/prima-pagina.jpg") + pictureFirst(Self.maldives, image: Self.island) + "</body></html>"
        let api = "[{\"id\":2445792,\"jetpack_featured_media_url\":\"\(Self.podium.replacing("/", with: "\\/"))\"}]"
        let client = StubClient([("https://hotnews.ro/feed", 200, feed), ("https://hotnews.ro/wp-json/wp/v2/posts?include=2445792&", apiAnswers ? 200 : 503, api),
                                 ("https://hotnews.ro", 200, homepage)])
        let snapshot = await FeedService(client: client, health: SourceHealthTracker()).refresh(validators: [:], sources: [.hotnews])
        guard case .fresh(let articles) = snapshot.results[.hotnews] else {
            Issue.record("no fresh articles")
            return
        }
        #expect(articles.first?.imageURL?.path() == path(apiAnswers ? Self.podium : "\(Self.uploads)/prima-pagina.jpg"))
    }

    @Test("Article page: og:image, twitter:image, JSON-LD, then its own figure; never a sidebar, a related story or a logo")
    func pageImages() throws {
        let base = try #require(URL(string: Self.solomon))
        func image(_ html: String) -> String? { ThumbnailExtractor.pageImage(html: html, baseURL: base)?.lastPathComponent }
        let body = "<aside><img src=\"/u/lateral.jpg\"></aside><article><div class=\"related\"><img src=\"/u/alta.jpg\"></div><div class=\"promo\"><img src=\"/u/promo.jpg\"></div><figure><img src=\"/u/erou.jpg\"></figure></article>"
        let jsonLD = "<script type=\"application/ld+json\">{\"@type\":\"NewsArticle\",\"image\":{\"@type\":\"ImageObject\",\"url\":\"https://hotnews.ro/u/ld.jpg\"}}</script>"
        #expect(image("<meta property=\"og:image\" content=\"\(Self.podium)\">" + jsonLD + body) == URL(string: Self.podium)?.lastPathComponent)
        #expect(image("<meta property=\"og:image\" content=\"https://stirileprotv.ro/static/Stirileprotv-og.png\"><meta name=\"twitter:image\" content=\"/u/tw.jpg\">" + body) == "tw.jpg")
        #expect(image(jsonLD + body) == "ld.jpg")
        #expect(image(body) == "erou.jpg")
        #expect(image("<h1>Titlu</h1><div class=\"banner-top\"><img src=\"/u/banner.jpg\"></div><div class=\"elementor-widget-image\"><img src=\"/u/erou.jpg\"></div>") == "erou.jpg")
        #expect(image("<h1>Titlu</h1><div class=\"sidebar\"><img src=\"/u/lateral.jpg\"></div>") == nil)
    }

    // MARK: Reader → store

    @Test("Opening the article puts the page's picture in the store, and the next refresh keeps it", arguments: [Self.island, nil])
    func readerHeals(wrong: String?) async throws {
        let store = try ArticleStore(fileURL: Self.temporaryFile())
        let shown = Self.article(Self.solomon, image: wrong)
        await store.upsert([shown])
        await store.save(shown)
        let client = HTTPClient(gate: .roomy()) { request in
            (Data(Self.page(image: Self.podium).utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let content = try await ArticleContentService(client: client, store: store).content(for: shown)
        #expect(content.leadImageURL?.absoluteString == Self.podium)
        #expect(await store.cachedArticles().first?.imageURL?.absoluteString == Self.podium)
        #expect(await store.savedEntries().first?.article.imageURL?.absoluteString == Self.podium)
        // A feed or homepage that still shows the other picture.
        await store.upsert([Self.article(Self.solomon, image: Self.island)])
        #expect(await store.cachedArticles().first?.imageURL?.absoluteString == Self.podium)
        #expect(shown.keepingPicture(of: shown.withPageImage(URL(string: Self.podium))).imageURL?.absoluteString == Self.podium)
    }

    @Test("A story opened before the fix heals from its cached text, without the network")
    func cachedTextHeals() async throws {
        let store = try ArticleStore(fileURL: Self.temporaryFile())
        let shown = Self.article(Self.solomon, image: Self.island)
        await store.upsert([shown])
        let read = ArticleExtractor.extract(html: Self.page(image: Self.podium), url: shown.url)
        await store.storeExtracted(read, for: shown)
        let client = HTTPClient(gate: .roomy()) { _ in throw URLError(.notConnectedToInternet) }
        _ = try await ArticleContentService(client: client, store: store).content(for: shown)
        #expect(await store.cachedArticles().first?.imageURL?.absoluteString == Self.podium)
    }

    @Test("The same photo in another size, a logo or no picture change nothing")
    func nothingToHeal() {
        let shown = Self.article(Self.solomon, image: Self.podium + "?w=1024")
        for page in [Self.podium, "https://stirileprotv.ro/static/Stirileprotv-og.png"] { #expect(shown.withPageImage(URL(string: page)) == shown) }
        #expect(shown.withPageImage(nil) == shown)
    }

    @Test("Schema v15 forgets the pictures taken from the homepage's neighbours and nothing else")
    func migration() async throws {
        let file = Self.temporaryFile()
        let digi = "https://www.digi24.ro/stiri/un-titlu-de-la-digi-4077061"
        do {
            let store = try ArticleStore(fileURL: file)
            let opened = Self.article(Self.maldives, image: Self.podium + "?w=1024", title: "Rezervările în Maldive s-au dublat")
            await store.upsert([Self.article(Self.solomon, image: Self.island + "?w=1024"), opened, Self.article(Self.sleep, image: "\(Self.uploads)/somn.jpg", title: "Șase semne legate de somn"),
                                Self.article(digi, image: "https://s.iw.ro/foto.jpg?w=300", source: .digi24, title: "Un titlu de la Digi24")])
            await store.storeExtracted(ExtractedArticle(title: "Maldive", author: nil, publishedAt: nil, leadImageURL: URL(string: Self.island), blocks: [.paragraph("Text")], method: .sourceRules), id: opened.id)
            try SQLiteDatabase(path: file.path(percentEncoded: false)).execute("PRAGMA user_version = 14")
        }
        let store = try ArticleStore(fileURL: file)
        #expect(await store.userVersion() == ArticleStore.schemaVersion)
        let pictures = Dictionary(uniqueKeysWithValues: await store.cachedArticles().map { ($0.slug, $0.imageURL?.absoluteString) })
        #expect(pictures.count == 4)
        #expect(pictures[slug(Self.solomon)] == .some(nil))
        #expect(pictures[slug(Self.maldives)] == Self.island)
        #expect(pictures[slug(Self.sleep)] == "\(Self.uploads)/somn.jpg")
        #expect(pictures[slug(digi)] == "https://s.iw.ro/foto.jpg?w=300")
        // The search index forgot it too, so a refresh does not bring it back.
        #expect(await store.settlingDates([Self.article(Self.solomon, image: nil)]).first?.imageURL == nil)
    }

    // MARK: Clusters

    @Test("A story on several outlets shows its lead article's picture; another outlet's only stands in when there is none")
    func clusterPicture() throws {
        let now = Date.now
        let lead = Self.article(Self.solomon, image: Self.podium, published: now)
        let other = Self.article("https://www.digi24.ro/stiri/adrian-solomon-raspuns-4077061", image: "https://s.iw.ro/digi.jpg", source: .digi24, published: now.addingTimeInterval(60))
        let logo = Self.article("https://stirileprotv.ro/stiri/politic/adrian-solomon-raspuns-lui-simion.html", image: "https://stirileprotv.ro/static/Stirileprotv-og.png", source: .protv, published: now.addingTimeInterval(120))
        let story = try #require(ImportanceScorer().rank(clusters: [[other, logo, lead]], homepageSlugs: [.hotnews: [lead.slug]], now: now).first)
        #expect(story.lead.id == lead.id && story.lead.imageURL == lead.imageURL)
        #expect(story.coverageImageURL == other.imageURL)
        for source in [NewsSource.digi24, .hotnews] {
            let focused = story.focused(on: source)
            #expect(focused.lead.source == source && focused.lead.imageURL == (source == .digi24 ? other : lead).imageURL)
        }
        #expect(RankedStory(article: lead).coverageImageURL == nil)
    }
}
