import Foundation
import Testing
@testable import StiriCore

/// Custom RSS / Atom sources: parsing, discovery, logos, OPML and persistence.
///
/// Every test registers its own uniquely named source (and never enables it in the shared
/// registry unless needed), so suites running in parallel never see each other's sources in
/// `NewsSource.allCases`.
@Suite("Custom RSS sources")
struct CustomSourcesTests {
    static let now = Date(timeIntervalSince1970: 1_797_350_000) // 14 Dec 2026

    static func register(_ host: String, wordpress: Bool = false, enabled: Bool = false) -> CustomSource {
        let site = URL(string: "https://www.\(host)/")!
        let source = CustomSource(id: CustomSource.makeID(siteURL: site, existing: []) + "-" + UUID().uuidString.prefix(6).lowercased(),
                                  name: host, feedURL: URL(string: "https://www.\(host)/feed")!, siteURL: site,
                                  isWordPress: wordpress, isEnabled: enabled)
        CustomSourceRegistry.shared.upsert(source)
        return source
    }

    // Shape of g4media.ro/feed (verified December 2026): RSS 2.0, WordPress generator, a
    // cropped site icon as channel image, media:content + enclosure, desk bylines.
    static let rss = """
    <?xml version="1.0" encoding="UTF-8"?>
    <rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:dc="http://purl.org/dc/elements/1.1/"
         xmlns:media="http://search.yahoo.com/mrss/" xmlns:atom="http://www.w3.org/2005/Atom">
    <channel>
      <title>G4Media.ro - Ultimele știri</title>
      <atom:link href="https://www.g4media.ro/feed" rel="self" type="application/rss+xml" />
      <link>https://www.g4media.ro</link>
      <description>Știri</description>
      <generator>https://wordpress.org/?v=7.1.5</generator>
      <image><url>https://www.g4media.ro/wp-content/uploads/2018/03/cropped-fav-1-60x60.png</url><title>G4Media.ro</title><link>https://www.g4media.ro</link></image>
      <item>
        <title><![CDATA[Ministerul Sănătății anunță noi reguli pentru spitale]]></title>
        <link>https://www.g4media.ro/ministerul-sanatatii-anunta-noi-reguli.html</link>
        <dc:creator><![CDATA[Ion Popescu]]></dc:creator>
        <pubDate>Sun, 13 Dec 2026 20:40:09 +0000</pubDate>
        <category><![CDATA[Social]]></category>
        <category><![CDATA[Sănătate]]></category>
        <guid isPermaLink="false">https://www.g4media.ro/?p=101</guid>
        <description><![CDATA[<p>Rezumat &amp; detalii</p>]]></description>
        <media:content url="https://www.g4media.ro/wp-content/uploads/2026/12/spital.jpg" medium="image" />
        <enclosure url="https://www.g4media.ro/wp-content/uploads/2026/12/spital-1024x683.jpg" length="500" type="image/jpeg" />
      </item>
      <item>
        <title>Bacalaureat 2027: calendarul examenelor a fost publicat</title>
        <link>https://www.g4media.ro/bacalaureat-2027-calendar.html</link>
        <author>redactia@g4media.ro (Maria Ionescu)</author>
        <pubDate>Mon, 14 Dec 2026 09:15:00 +0200</pubDate>
        <category>Educație</category>
        <content:encoded><![CDATA[<p><img src="https://pixel.wp.com/t.gif" width="1" height="1"><img src="https://www.g4media.ro/wp-content/uploads/2026/12/bac.jpg" width="800"></p>]]></content:encoded>
      </item>
      <item>
        <title>Știre fără dată</title>
        <link>https://www.g4media.ro/stire-fara-data.html</link>
        <dc:creator>-</dc:creator>
      </item>
      <item>
        <title></title>
        <link>https://www.g4media.ro/guvernul-a-adoptat-bugetul.html</link>
        <pubDate>Mon, 14 Dec 2026 10:00:00 +0000</pubDate>
      </item>
    </channel>
    </rss>
    """

    static let atom = """
    <?xml version="1.0" encoding="utf-8"?>
    <feed xmlns="http://www.w3.org/2005/Atom" xmlns:media="http://search.yahoo.com/mrss/">
      <title>Euronews România</title>
      <link rel="alternate" href="https://www.euronews.ro/"/>
      <link rel="self" href="https://www.euronews.ro/atom.xml"/>
      <logo>https://www.euronews.ro/logo-512.png</logo>
      <icon>https://www.euronews.ro/favicon.ico</icon>
      <updated>2026-12-14T12:00:00Z</updated>
      <entry>
        <title type="html">Summitul UE &amp; bugetul european</title>
        <link rel="alternate" type="text/html" href="https://www.euronews.ro/articole/summitul-ue-bugetul"/>
        <id>tag:euronews.ro,2026:1</id>
        <published>2026-12-14T11:30:00+02:00</published>
        <updated>2026-12-14T12:45:00+02:00</updated>
        <author><name>Ana Ene</name><email>ana@euronews.ro</email></author>
        <category term="Externe"/>
        <summary>Liderii europeni discută bugetul.</summary>
        <media:thumbnail url="https://www.euronews.ro/img/summit.jpg"/>
      </entry>
      <entry>
        <title>Doar actualizat</title>
        <link href="https://www.euronews.ro/articole/doar-actualizat"/>
        <updated>2026-12-13T08:00:00Z</updated>
      </entry>
    </feed>
    """

    // MARK: Parsing

    @Test("RSS 2.0: exact RFC 822 dates, authors normalized, thumbnails, categories incl. Sănătate & Educație")
    func parsesRSS() throws {
        let source = Self.register("g4media.ro")
        let feed = try CustomFeedParser.parse(Data(Self.rss.utf8))
        #expect(feed.format == .rss2)
        #expect(feed.channel.title == "G4Media.ro - Ultimele știri")
        #expect(feed.channel.generator.contains("wordpress"))
        let articles = CustomFeedParser.articles(from: feed.items, source: source.source, now: Self.now)
        #expect(articles.count == 4)

        let health = try #require(articles.first { $0.title.hasPrefix("Ministerul") })
        #expect(health.source == source.source)
        #expect(health.hasVerifiedDate)
        #expect(health.publishedAt == ISO8601DateFormatter().date(from: "2026-12-13T20:40:09Z"))
        #expect(health.author == "Ion Popescu")
        #expect(health.imageURL?.absoluteString == "https://www.g4media.ro/wp-content/uploads/2026/12/spital.jpg")
        #expect(health.category == .sanatate)
        #expect(health.summary == "Rezumat & detalii")

        let bac = try #require(articles.first { $0.title.hasPrefix("Bacalaureat") })
        #expect(bac.author == "Maria Ionescu")
        #expect(bac.category == .educatie)
        #expect(bac.publishedAt == ISO8601DateFormatter().date(from: "2026-12-14T07:15:00Z"))
        // The tracking pixel is skipped; the editorial image in content:encoded is used.
        #expect(bac.imageURL?.absoluteString == "https://www.g4media.ro/wp-content/uploads/2026/12/bac.jpg")
    }

    @Test("A feed item without a date is unknown, never 'now'; a dash byline is no author")
    func missingDate() throws {
        let source = Self.register("g4media.ro")
        let articles = CustomFeedParser.articles(from: Data(Self.rss.utf8), source: source.source, now: Self.now)
        let undated = try #require(articles.first { $0.title == "Știre fără dată" })
        #expect(!undated.hasVerifiedDate)
        #expect(undated.datePrecision == .unknown)
        #expect(undated.author == nil)
    }

    @Test("An empty headline becomes a slug placeholder that hydration replaces")
    func emptyTitle() throws {
        let source = Self.register("g4media.ro")
        let articles = CustomFeedParser.articles(from: Data(Self.rss.utf8), source: source.source, now: Self.now)
        let placeholder = try #require(articles.first { $0.url.absoluteString.hasSuffix("guvernul-a-adoptat-bugetul.html") })
        #expect(placeholder.isPlaceholderTitle)
    }

    @Test("Atom 1.0: published beats updated, author name, link href, term category, media thumbnail, channel logo")
    func parsesAtom() throws {
        let source = Self.register("euronews.ro")
        let feed = try CustomFeedParser.parse(Data(Self.atom.utf8))
        #expect(feed.format == .atom)
        #expect(feed.channel.title == "Euronews România")
        #expect(feed.channel.link == "https://www.euronews.ro/")
        #expect(feed.channel.imageURL == "https://www.euronews.ro/logo-512.png")
        let articles = CustomFeedParser.articles(from: feed.items, source: source.source, now: Self.now)
        let summit = try #require(articles.first)
        #expect(summit.title == "Summitul UE & bugetul european")
        #expect(summit.url.absoluteString == "https://www.euronews.ro/articole/summitul-ue-bugetul")
        #expect(summit.publishedAt == ISO8601DateFormatter().date(from: "2026-12-14T09:30:00Z"))
        #expect(summit.author == "Ana Ene")
        #expect(summit.category == .extern)
        #expect(summit.imageURL?.absoluteString == "https://www.euronews.ro/img/summit.jpg")
        let updatedOnly = try #require(articles.last)
        #expect(updatedOnly.hasVerifiedDate)
        #expect(updatedOnly.publishedAt == ISO8601DateFormatter().date(from: "2026-12-13T08:00:00Z"))
    }

    @Test("RSS 1.0 (RDF) with dc:date and Romanian / named-zone dates")
    func parsesRDFAndOddDates() throws {
        let rdf = """
        <?xml version="1.0"?>
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns="http://purl.org/rss/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/">
          <channel rdf:about="https://exemplu.ro/"><title>Exemplu</title><link>https://exemplu.ro/</link></channel>
          <item rdf:about="https://exemplu.ro/a"><title>Primul articol</title><link>https://exemplu.ro/primul-articol</link>
            <dc:date>2026-12-14T08:00:00+02:00</dc:date><dc:creator>Autor: Dan Pop</dc:creator></item>
          <item rdf:about="https://exemplu.ro/b"><title>Al doilea articol</title><link>https://exemplu.ro/al-doilea-articol</link>
            <pubDate>Mon, 14 Dec 2026 09:00:00 GMT</pubDate></item>
          <item rdf:about="https://exemplu.ro/c"><title>Al treilea articol</title><link>https://exemplu.ro/al-treilea-articol</link>
            <pubDate>14 decembrie 2026, 10:30</pubDate></item>
        </rdf:RDF>
        """
        let source = Self.register("exemplu.ro")
        let feed = try CustomFeedParser.parse(Data(rdf.utf8))
        #expect(feed.format == .rdf)
        let articles = CustomFeedParser.articles(from: feed.items, source: source.source, now: Self.now)
        #expect(articles.count == 3)
        #expect(articles.allSatisfy { $0.hasVerifiedDate })
        #expect(articles[0].publishedAt == ISO8601DateFormatter().date(from: "2026-12-14T06:00:00Z"))
        #expect(articles[0].author == "Dan Pop")
        #expect(articles[1].publishedAt == ISO8601DateFormatter().date(from: "2026-12-14T09:00:00Z"))
        #expect(articles[2].publishedAt == ISO8601DateFormatter().date(from: "2026-12-14T08:30:00Z"))
    }

    @Test("HTML is not a feed")
    func htmlIsNotFeed() {
        #expect(!CustomFeedParser.looksLikeFeed(Data("<!DOCTYPE html><html><body>x</body></html>".utf8)))
        #expect(throws: (any Error).self) { try CustomFeedParser.parse(Data("<html><body>x</body></html>".utf8)) }
    }

    // MARK: Discovery

    @Test("Address normalization and duplicate keys")
    func normalization() {
        #expect(FeedDiscovery.normalizeInput("economedia.ro")?.absoluteString == "https://economedia.ro/")
        #expect(FeedDiscovery.normalizeInput(" https://www.G4Media.ro/feed ")?.absoluteString == "https://www.g4media.ro/feed")
        #expect(FeedDiscovery.normalizeInput("nu e un link") == nil)
        #expect(FeedDiscovery.normalizeInput("localhost") == nil)
        #expect(FeedDiscovery.canonicalKey(URL(string: "http://www.g4media.ro/feed/")!)
            == FeedDiscovery.canonicalKey(URL(string: "https://g4media.ro/feed")!))
    }

    @Test("HTML <link rel=alternate> feeds are found (comment feeds skipped)")
    func alternateLinks() {
        let html = """
        <html><head>
        <link rel="alternate" type="application/rss+xml" title="Site » Flux comentarii" href="/comments/feed/">
        <link rel="alternate" type="application/rss+xml" title="Site" href="/feed/">
        <link rel="alternate" type="application/atom+xml" href="https://site.ro/atom.xml">
        <link rel="stylesheet" href="/style.css">
        </head></html>
        """
        let links = FeedDiscovery.alternateFeedLinks(html: html, baseURL: URL(string: "https://site.ro/")!)
        #expect(links.map(\.absoluteString) == ["https://site.ro/feed/", "https://site.ro/atom.xml"])
    }

    @Test("Clean site names and WordPress detection")
    func namesAndWordPress() {
        #expect(FeedDiscovery.cleanName("G4Media.ro - Ultimele știri", fallbackHost: nil) == "G4Media.ro")
        #expect(FeedDiscovery.cleanName("Economedia.ro RSS Feed", fallbackHost: nil) == "Economedia.ro")
        #expect(FeedDiscovery.cleanName("", fallbackHost: "www.spotmedia.ro") == "spotmedia.ro")
        #expect(FeedDiscovery.detectWordPress(generator: "https://wordpress.org/?v=7.2", html: nil, items: []) == true)
        var spot = RSSItem()
        spot.imageURL = "https://spotmedia.ro/wp-content/uploads/2020/11/Piata-Mare-Sibiu-2-1024x733.jpg"
        #expect(FeedDiscovery.detectWordPress(generator: "", html: nil, items: [spot]) == true)
        #expect(FeedDiscovery.detectWordPress(generator: "", html: "<html></html>", items: []) == nil)
        #expect(FeedDiscovery.isWordPressProbeAnswer(Data(#"[{"id":1,"link":"https://x.ro/a"}]"#.utf8)))
        #expect(!FeedDiscovery.isWordPressProbeAnswer(Data("<html>".utf8)))
    }

    @Test("Discovery: a plain site address finds the feed via <link rel=alternate>, name, WordPress and logo")
    func discoverFromSite() async throws {
        let home = """
        <html><head><meta property="og:site_name" content="Economedia.ro">
        <link rel="alternate" type="application/rss+xml" href="https://economedia.ro/feed">
        <link rel="https://api.w.org/" href="https://economedia.ro/wp-json/">
        <link rel="icon" href="/favicon-16x16.png" sizes="16x16" type="image/png">
        <link rel="apple-touch-icon" href="/apple-touch-icon.png" sizes="180x180">
        <script type="application/ld+json">{"@context":"https://schema.org","@graph":[
          {"@type":"WebSite","url":"https://economedia.ro/"},
          {"@type":"NewsMediaOrganization","url":"https://economedia.ro/","logo":{"@type":"ImageObject","url":"https://economedia.ro/logo-economedia.png"}}]}
        </script></head><body></body></html>
        """
        let client = StubClient([
            ("https://economedia.ro/feed", 200, Self.rss.replacing("G4Media.ro - Ultimele știri", with: "Economedia.ro")),
            ("https://economedia.ro/", 200, home),
        ])
        let service = CustomSourceDiscoveryService(client: client)
        let found = try await service.discover("economedia.ro")
        #expect(found.feedURL.absoluteString == "https://economedia.ro/feed")
        #expect(found.name == "Economedia.ro")
        #expect(found.isWordPress)
        #expect(found.logoCandidates.first?.url.absoluteString == "https://economedia.ro/logo-economedia.png")
        #expect(!found.items.isEmpty)
    }

    @Test("Discovery: a direct feed URL is used as is; a site without links falls back to /feed")
    func discoverDirectAndProbe() async throws {
        let direct = StubClient([("https://www.g4media.ro/feed", 200, Self.rss), ("https://www.g4media.ro/", 200, "<html></html>")])
        let found = try await CustomSourceDiscoveryService(client: direct).discover("https://www.g4media.ro/feed")
        #expect(found.feedURL.absoluteString == "https://www.g4media.ro/feed")
        #expect(found.siteURL.absoluteString == "https://www.g4media.ro/")
        #expect(found.name == "G4Media.ro")
        #expect(found.isWordPress)

        let probe = StubClient([("https://spotmedia.ro/feed", 200, Self.rss), ("https://spotmedia.ro/", 200, "<html><body>Știri</body></html>")])
        let probed = try await CustomSourceDiscoveryService(client: probe).discover("spotmedia.ro")
        #expect(probed.feedURL.absoluteString == "https://spotmedia.ro/feed")
    }

    @Test("Discovery errors are clear: no feed / unreachable / invalid")
    func discoveryErrors() async {
        let noFeed = StubClient([("https://fara-flux.ro/", 200, "<html><body>nimic</body></html>")])
        await #expect(throws: CustomSourceError.noFeedFound) {
            _ = try await CustomSourceDiscoveryService(client: noFeed).discover("fara-flux.ro")
        }
        await #expect(throws: CustomSourceError.invalidAddress) {
            _ = try await CustomSourceDiscoveryService(client: StubClient([])).discover("nu e link")
        }
        await #expect(throws: CustomSourceError.self) {
            _ = try await CustomSourceDiscoveryService(client: StubClient([])).discover("https://jos.ro/feed")
        }
    }

    // MARK: Logos

    @Test("Logo priority: JSON-LD publisher logo beats the 16×16 favicon; touch icon beats small icons")
    func logoPriority() {
        let html = """
        <html><head>
        <link rel="icon" href="/favicon-16x16.png" sizes="16x16" type="image/png">
        <link rel="shortcut icon" href="/favicon.ico">
        <link rel="apple-touch-icon" href="/touch-120.png" sizes="120x120">
        <link rel="apple-touch-icon" href="/touch-180.png" sizes="180x180">
        <script type="application/ld+json">{"@type":"NewsArticle","publisher":{"@type":"NewsMediaOrganization","name":"Site","logo":{"url":"https://site.ro/brand/logo.png"}}}</script>
        </head><body><header><img class="site-logo" src="/img/header-logo.png"><img class="partner-logo" src="/img/sponsor.png"></header></body></html>
        """
        let candidates = SourceLogoDiscovery.candidates(homepageHTML: html, siteURL: URL(string: "https://site.ro/")!, channel: nil)
        let urls = candidates.map(\.url.absoluteString)
        #expect(urls.first == "https://site.ro/brand/logo.png")
        #expect(urls.firstIndex(of: "https://site.ro/touch-180.png")! < urls.firstIndex(of: "https://site.ro/touch-120.png")!)
        #expect(urls.firstIndex(of: "https://site.ro/touch-120.png")! < urls.firstIndex(of: "https://site.ro/favicon-16x16.png")!)
        #expect(urls.contains("https://site.ro/img/header-logo.png"))
        #expect(!urls.contains("https://site.ro/img/sponsor.png"))
        #expect(urls.last == "https://site.ro/favicon.ico")
    }

    @Test("Without JSON-LD the apple-touch-icon is chosen over the favicon; WordPress site icons are upsized")
    func touchIconFallback() {
        let html = #"<html><head><link rel="icon" href="/favicon.ico"><link rel="apple-touch-icon" href="/apple-touch-icon.png"></head></html>"#
        let candidates = SourceLogoDiscovery.candidates(homepageHTML: html, siteURL: URL(string: "https://x.ro/")!, channel: nil)
        #expect(candidates.first?.url.absoluteString == "https://x.ro/apple-touch-icon.png")

        var channel = FeedChannel()
        channel.imageURL = "https://spotmedia.ro/wp-content/uploads/2021/04/cropped-spotmediaro-logo-1-32x32.png"
        let wp = SourceLogoDiscovery.candidates(homepageHTML: nil, siteURL: URL(string: "https://spotmedia.ro/")!, channel: channel)
        #expect(wp.first?.url.absoluteString == "https://spotmedia.ro/wp-content/uploads/2021/04/cropped-spotmediaro-logo-1.png")
        #expect(wp.map(\.url.absoluteString).contains("https://spotmedia.ro/wp-content/uploads/2021/04/cropped-spotmediaro-logo-1-192x192.png"))
    }

    @Test("Logo bytes: HTML, empty, oversized and SVG payloads are rejected")
    func logoValidation() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + Array(repeating: 0, count: 32))
        #expect(LogoImageValidator.format(of: png) == .png)
        #expect(LogoImageValidator.format(of: Data("<!DOCTYPE html><html>404</html>".utf8)) == nil)
        #expect(LogoImageValidator.format(of: Data()) == nil)
        #expect(LogoImageValidator.format(of: Data("<svg xmlns='http://www.w3.org/2000/svg'></svg>".utf8)) == nil)
        #expect(LogoImageValidator.format(of: png + Data(count: 2 * 1024 * 1024)) == nil)
    }

    @Test("Logo download skips broken candidates")
    func logoDownload() async {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + Array(repeating: 1, count: 64))
        let client = StubClient(dataRoutes: [("https://x.ro/logo.png", 200, Data("<html>nu</html>".utf8)),
                                             ("https://x.ro/touch.png", 200, png)])
        let service = CustomSourceDiscoveryService(client: client)
        let result = await service.downloadLogo([
            LogoCandidate(url: URL(string: "https://x.ro/missing.png")!, kind: .structuredData),
            LogoCandidate(url: URL(string: "https://x.ro/logo.png")!, kind: .feedImage),
            LogoCandidate(url: URL(string: "https://x.ro/touch.png")!, kind: .touchIcon),
        ])
        #expect(result?.url.absoluteString == "https://x.ro/touch.png")
    }

    // MARK: Ids and model

    @Test("Ids: built-in raw values unchanged, custom ids stable and collision-free, codable as a bare string")
    func ids() throws {
        #expect(NewsSource.builtIn.map(\.rawValue) == ["digi24", "protv", "observator", "agerpres", "kanald", "hotnews"])
        #expect(NewsSource(rawValue: "hotnews") == .hotnews)
        #expect(NewsSource(rawValue: "necunoscut") == nil)
        let site = URL(string: "https://www.g4media.ro/")!
        #expect(CustomSource.makeID(siteURL: site, existing: []) == "custom:g4media-ro")
        #expect(CustomSource.makeID(siteURL: site, existing: ["custom:g4media-ro"]) == "custom:g4media-ro-2")
        #expect(NewsSource(rawValue: "custom:g4media-ro")?.isCustom == true)
        // A stored article of a built-in outlet (pre-upgrade JSON) still decodes.
        let legacy = #"{"id":"x","source":"digi24","title":"T","summary":"","url":"https://www.digi24.ro/stiri/a-1234567","publishedAt":0,"category":"actualitate","isNoise":false}"#
        let article = try JSONDecoder().decode(Article.self, from: Data(legacy.utf8))
        #expect(article.source == .digi24)
        let encoded = String(decoding: try JSONEncoder().encode([NewsSource.observator]), as: UTF8.self)
        #expect(encoded == #"["observator"]"#)
        let custom = Self.register("spotmedia.ro")
        let roundTrip = try JSONDecoder().decode(NewsSource.self, from: JSONEncoder().encode(custom.source))
        #expect(roundTrip == custom.source)
        #expect(roundTrip.displayName == "spotmedia.ro")
    }

    @Test("Custom sources answer feed, homepage, monogram and accent; removed ones still have a name")
    func customPresentation() {
        let source = Self.register("economedia.ro", wordpress: true)
        let news = source.source
        if case .rss(let url) = news.feedKind { #expect(url == source.feedURL) } else { Issue.record("expected RSS") }
        #expect(news.homepageURL == source.siteURL)
        #expect(news.isWordPress)
        #expect(news.monogram == "EC")
        #expect(news.brandHex == CustomSource.hexValue(source.accentHex))
        #expect(CustomSource.fallbackName(forID: "custom:g4media-ro") == "g4media.ro")
        #expect(CustomSource.monogram(for: "Euronews România") == "ER")
        #expect(NewsSource.digi24 < news)
    }

    @Test("A custom source's own name as byline is a desk byline")
    func ownNameIsDesk() {
        let source = Self.register("spotmedia.ro")
        _ = source
        #expect(AuthorNormalizer.isDesk("spotmedia.ro"))
        #expect(!AuthorNormalizer.isDesk("Ion Popescu"))
    }

    // MARK: WordPress

    @Test("WordPress REST routes for custom sources: search, users, author posts, day window, embedded author & image")
    func wordpressRoutes() throws {
        let source = Self.register("economedia.ro", wordpress: true)
        let endpoints = ArchiveSearchProvider.endpoints(for: source.source, query: "inflație", page: 2)
        let rest = try #require(endpoints.first)
        #expect(rest.format == .wordpressJSON)
        #expect(rest.url.absoluteString.hasPrefix("https://www.economedia.ro/wp-json/wp/v2/posts?search=infla%C8%9Bie&per_page=100&page=2"))
        #expect(rest.url.absoluteString.contains("_embed=author,wp:featuredmedia"))
        #expect(ArchiveSearchProvider.hasAuthorArchive(source.source))
        #expect(ArchiveSearchProvider.hasRemoteSearch(source.source))
        let plain = Self.register("exemplu-fara-wp.ro")
        #expect(ArchiveSearchProvider.endpoints(for: plain.source, query: "x", page: 1).isEmpty)
        #expect(!ArchiveSearchProvider.hasRemoteSearch(plain.source))

        let site = WordPressSite(source.siteURL)
        let day = WordPressSite(URL(string: "https://www.economedia.ro/some/path?x=1")!).dayURL(CalendarDay.literal(2026, 12, 10), page: 1)
        #expect(day?.absoluteString.hasPrefix("https://www.economedia.ro/wp-json/wp/v2/posts?after=2026-12-09T21:00:00&before=2026-12-11T03:00:00") == true)
        #expect(site.usersURL(name: "Maria Dobrescu")?.absoluteString == "https://www.economedia.ro/wp-json/wp/v2/users?search=Maria%20Dobrescu&per_page=20&_fields=id,name,slug")
        #expect(WordPressSite.authorID(in: Data(#"[{"id":42,"name":"Maria Dobrescu","slug":"maria"}]"#.utf8), name: "maria dobrescu") == 42)

        let json = """
        [{"id":7,"date":"2026-12-14T17:53:39","date_gmt":"2026-12-14T15:53:39","link":"https://www.economedia.ro/industria-germana.html",
          "title":{"rendered":"Industria german&#259;"},"excerpt":{"rendered":"<p>Rezumat</p>"},
          "_embedded":{"author":[{"name":"Maria Dobrescu"}],
            "wp:featuredmedia":[{"source_url":"https://www.economedia.ro/wp-content/uploads/full.jpg",
              "media_details":{"sizes":{"medium_large":{"source_url":"https://www.economedia.ro/wp-content/uploads/768.jpg"}}}}]}}]
        """
        let articles = WordPressPostsParser.articles(from: Data(json.utf8), source: source.source, now: Self.now)
        let post = try #require(articles.first)
        #expect(post.author == "Maria Dobrescu")
        #expect(post.imageURL?.absoluteString == "https://www.economedia.ro/wp-content/uploads/768.jpg")
        #expect(post.publishedAt == ISO8601DateFormatter().date(from: "2026-12-14T15:53:39Z"))
        #expect(post.source == source.source)
    }

    @Test("Non-WordPress custom sources are searched locally: an empty, complete page, never a failure")
    func localOnlySearch() async {
        let plain = Self.register("local-doar.ro")
        let service = ArchiveSearchService(client: StubClient([]))
        let page = await service.fetchPage(source: plain.source, query: "buget", page: 1)
        #expect(page.articles == [])
        var ledger = ArchiveHarvestLedger(sources: [plain.source])
        _ = ledger.record(plain.source, page: 1, articles: page.articles)
        #expect(ledger.status(plain.source).state == .complete)
    }

    @Test("Feed refresh: custom sources use the universal parser and never download their homepage first")
    func feedServiceCustom() async {
        let source = Self.register("g4media.ro")
        let client = StubClient([(source.feedURL.absoluteString, 200, Self.rss)])
        let snapshot = await FeedService(client: client, health: SourceHealthTracker()).refresh(validators: [:], sources: [source.source])
        guard case .fresh(let articles) = snapshot.results[source.source] else {
            Issue.record("expected fresh articles")
            return
        }
        #expect(articles.count == 4)
        #expect(articles.allSatisfy { $0.source == source.source })
    }

    @Test("Feed refresh: a dead custom feed falls back to the WordPress REST list")
    func feedServiceWordPressFallback() async {
        let source = Self.register("wp-fallback.ro", wordpress: true)
        let json = #"[{"date_gmt":"2026-12-14T10:00:00","link":"https://www.wp-fallback.ro/a-b-c","title":{"rendered":"Titlu din REST"},"excerpt":{"rendered":""}}]"#
        let client = StubClient([("https://www.wp-fallback.ro/wp-json/wp/v2/posts", 200, json)])
        let snapshot = await FeedService(client: client, health: SourceHealthTracker()).refresh(validators: [:], sources: [source.source])
        guard case .fresh(let articles) = snapshot.results[source.source] else {
            Issue.record("expected fallback articles")
            return
        }
        #expect(articles.first?.title == "Titlu din REST")
        #expect(snapshot.health[source.source]?.strategy == .fallback)
    }

    @Test("Bounded concurrency: at most 4 operations at once, order kept")
    func limiter() async {
        let counter = ConcurrencyCounter()
        let results = await AsyncLimiter.map(Array(0..<12), limit: 4) { value -> Int in
            await counter.enter()
            try? await Task.sleep(for: .milliseconds(20))
            await counter.leave()
            return value * 2
        }
        #expect(results == (0..<12).map { $0 * 2 })
        #expect(await counter.peak <= 4)
        #expect(await counter.peak >= 2)
    }

    // MARK: OPML

    @Test("OPML: nested outlines, entities, duplicates and invalid entries")
    func opmlParse() throws {
        let opml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <opml version="1.0"><head><title>Abonamente</title></head><body>
          <outline text="Știri">
            <outline text="România">
              <outline type="rss" text="G4Media &amp; co" xmlUrl="https://www.g4media.ro/feed" htmlUrl="https://www.g4media.ro"/>
              <outline type="rss" title="Economedia" text="ignorat" xmlUrl="https://economedia.ro/feed?a=1&amp;b=2"/>
            </outline>
            <outline type="rss" text="Duplicat" xmlUrl="http://g4media.ro/feed/"/>
          </outline>
          <outline type="link" text="Fără flux" url="https://exemplu.ro"/>
          <outline type="rss" text="Invalid" xmlUrl="javascript:alert(1)"/>
          <outline type="rss" text="SpotMedia" xmlURL="https://spotmedia.ro/feed"/>
        </body></opml>
        """
        let feeds = try OPMLCodec.parse(Data(opml.utf8))
        #expect(feeds.map(\.title) == ["G4Media & co", "Economedia", "SpotMedia"])
        #expect(feeds[0].folders == ["Știri", "România"])
        #expect(feeds[0].siteURL?.absoluteString == "https://www.g4media.ro/")
        #expect(feeds[1].feedURL.absoluteString == "https://economedia.ro/feed?a=1&b=2")
        #expect(throws: OPMLCodec.ParseError.self) { try OPMLCodec.parse(Data("<html></html>".utf8)) }
    }

    @Test("OPML: export → import round trip with escaping; plan skips existing feeds and built-in outlets")
    func opmlRoundTrip() throws {
        let sources = [
            CustomSource(id: "custom:a-ro", name: "Știri & \"Analize\" <RO>", feedURL: URL(string: "https://a.ro/feed?x=1&y=2")!,
                         siteURL: URL(string: "https://a.ro/")!),
            CustomSource(id: "custom:b-ro", name: "B", feedURL: URL(string: "https://b.ro/rss.xml")!, siteURL: URL(string: "https://b.ro/")!),
        ]
        let outlines = OPMLCodec.feeds(custom: sources, includeBuiltIn: true, enabled: [.digi24, .agerpres])
        #expect(outlines.map(\.title) == ["Digi24", "Știri & \"Analize\" <RO>", "B"])
        let data = OPMLCodec.export(outlines, now: Self.now)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.hasPrefix("<?xml version=\"1.0\" encoding=\"UTF-8\"?>"))
        #expect(text.contains("<title>NewsRO — Surse RSS</title>"))
        #expect(text.contains("<dateCreated>"))
        #expect(text.contains("&amp;") && text.contains("&quot;") && text.contains("&lt;RO&gt;"))
        let back = try OPMLCodec.parse(data)
        #expect(back.map(\.title) == outlines.map(\.title))
        #expect(back.map(\.feedURL) == outlines.map(\.feedURL))
        #expect(!back.contains { $0.siteURL == nil })

        let plan = OPMLCodec.plan(back, existingKeys: [FeedDiscovery.canonicalKey(sources[1].feedURL)])
        #expect(plan.new.map(\.title) == ["Știri & \"Analize\" <RO>"])
        #expect(plan.duplicates == 2) // Digi24 (built in) + B (already added)
        #expect(OPMLImportSummary(added: 4, duplicates: 1).message == "Am importat 4 surse noi (1 deja existentă)")
    }

    @Test("Presets go through the same pipeline and hide once their site is added")
    func presets() {
        let added = CustomSource(id: "custom:g4media-ro", name: "G4Media.ro", feedURL: URL(string: "https://www.g4media.ro/feed")!,
                                 siteURL: URL(string: "https://www.g4media.ro/")!)
        let chips = CustomSourcePreset.suggestions.filter { !$0.isAdded(in: [added]) }
        #expect(chips.map(\.name) == ["Euronews RO", "Economedia", "SpotMedia"])
        #expect(CustomSourcePreset.suggestions.allSatisfy { FeedDiscovery.normalizeInput($0.address) != nil })
    }

    // MARK: Persistence & search

    private func makeStore() throws -> ArticleStore {
        try ArticleStore(fileURL: URL.temporaryDirectory.appending(path: "stiri-custom-\(UUID().uuidString)/db.sqlite"))
    }

    @Test("SQLite: upsert / edit / delete of custom sources; built-in rows untouched")
    func persistence() async throws {
        let store = try makeStore()
        #expect(await store.userVersion() == ArticleStore.schemaVersion)
        let builtIn = Fixture.article("Guvernul a adoptat bugetul", source: .digi24)
        await store.upsert([builtIn])
        var source = Self.register("persist.ro", wordpress: true)
        source.logoFilename = "persist.png"
        await store.upsertCustomSource(source)
        #expect(await store.customSources().map(\.id) == [source.id])
        #expect(await store.customSources().first?.logoFilename == "persist.png")
        source.name = "Persist RO"
        source.isEnabled = false
        await store.upsertCustomSource(source)
        let loaded = try #require(await store.customSources().first)
        #expect(loaded.name == "Persist RO")
        #expect(!loaded.isEnabled)
        #expect(loaded.isWordPress)
        #expect(loaded.addedAt.timeIntervalSince1970.rounded() == source.addedAt.timeIntervalSince1970.rounded())
        #expect(await store.customFeedKeys() == [FeedDiscovery.canonicalKey(source.feedURL)])
        await store.deleteCustomSource(id: source.id, removeCachedArticles: true)
        #expect(await store.customSources().isEmpty)
        #expect(await store.article(id: builtIn.id)?.source == .digi24)
    }

    @Test("FTS5: custom articles are searchable by keyword and by written-back author; deletion keeps saved stories")
    func searchAndDelete() async throws {
        let store = try makeStore()
        let source = Self.register("cautare.ro")
        await store.upsertCustomSource(source)
        let articles = CustomFeedParser.articles(from: Data(Self.rss.utf8), source: source.source, now: Self.now)
            .map { article in
                // Same canonical URLs per test source would collide across tests: rebase on its host.
                let url = URL(string: article.url.absoluteString.replacing("www.g4media.ro", with: "www.cautare.ro"))!
                return Article(id: URLCanonicalizer.canonical(url), source: article.source, title: article.title, summary: article.summary,
                               url: url, imageURL: article.imageURL, publishedAt: article.publishedAt, category: article.category,
                               rawCategory: article.rawCategory, isNoise: article.isNoise, author: article.author,
                               datePrecision: article.datePrecision)
            }
        await store.upsert(articles)
        let hits = await store.searchLocal(SearchQuery(text: "bacalaureat"))
        #expect(hits.map(\.source) == [source.source])
        #expect(await store.searchLocal(SearchQuery(text: "spitale", sources: [source.source])).count == 1)

        // Author write-back (enrichment) reaches the index.
        let undated = try #require(articles.first { $0.title == "Știre fără dată" })
        await store.recordAuthor("Elena Vasile", for: undated)
        let byAuthor = await store.searchLocal(SearchQuery(text: "Elena Vasile", mode: .author))
        #expect(byAuthor.map(\.id) == [undated.id])
        #expect(await store.customSourceArticleCounts()[source.id] == articles.count)

        let kept = try #require(articles.first { $0.title.hasPrefix("Bacalaureat") })
        await store.save(kept)
        await store.deleteCustomSource(id: source.id, removeCachedArticles: true)
        let after = await store.searchLocal(SearchQuery(text: "bacalaureat"))
        #expect(after.map(\.id) == [kept.id])
        #expect(await store.searchLocal(SearchQuery(text: "spitale")).isEmpty)
        #expect(await store.savedEntries().map(\.id) == [kept.id])
    }

    @Test("Logo files live in their own folder and are removed with the source")
    func logoStorage() throws {
        let storage = CustomLogoStorage(directory: URL.temporaryDirectory.appending(path: "logos-\(UUID().uuidString)", directoryHint: .isDirectory))
        let name = CustomLogoStorage.filename(for: "custom:g4media-ro", logoURL: URL(string: "https://g4media.ro/logo.png"))
        #expect(name.hasPrefix("g4media-ro-") && name.hasSuffix(".png"))
        try storage.write(Data([1, 2, 3]), filename: name)
        try storage.write(Data([4]), filename: "orfan.png")
        #expect(storage.read(name) == Data([1, 2, 3]))
        storage.removeOrphans(keeping: [name])
        #expect(storage.read("orfan.png") == nil)
        storage.remove(name)
        #expect(storage.read(name) == nil)
    }
}

actor ConcurrencyCounter {
    private(set) var current = 0
    private(set) var peak = 0

    func enter() {
        current += 1
        peak = max(peak, current)
    }

    func leave() { current -= 1 }
}

@Suite("Logo contrast")
struct ContrastTests {
    @Test("A pale accent is darkened behind white artwork; a strong one is kept")
    func plates() {
        #expect(Contrast.behindWhite(0x2F6FD6) == 0x2F6FD6)
        for pale: UInt32 in [0xFFFFFF, 0xFFE600, 0x9FE8C0, 0xF5A623] {
            let plate = Contrast.behindWhite(pale)
            #expect(plate != pale && Contrast.ratio(Contrast.luminance(hex: plate), 1) >= 3)
        }
        for source in NewsSource.builtIn {
            #expect(Contrast.ratio(Contrast.luminance(hex: source.brandHex), 1) >= 3, "\(source)")
        }
    }
}
