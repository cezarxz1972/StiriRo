import Foundation
import Testing
@testable import StiriCore

@Suite("Thumbnail extraction")
struct ThumbnailTests {
    private let base = URL(string: "https://exemplu.ro/stiri/articol")!

    @Test("srcset picks a 600–1200 px rendition, else the closest useful one", arguments: [
        ("a.jpg 320w, b.jpg 768w, c.jpg 1600w", "b.jpg"),
        ("a.jpg 320w, c.jpg 1600w, d.jpg 2400w", "c.jpg"),
        ("a.jpg 150w, b.jpg 300w", "b.jpg"),
        ("a.jpg 1x, b.jpg 2x", "b.jpg"),
        ("https://cdn.ro/w_640,h_360/a.jpg 640w, https://cdn.ro/w_1600,h_900/a.jpg 1600w", "https://cdn.ro/w_640,h_360/a.jpg"),
        ("single.jpg", "single.jpg"),
    ])
    func srcset(value: String, expected: String) {
        #expect(ThumbnailExtractor.bestCandidate(srcset: value) == expected)
    }

    @Test("URLs: relative, protocol-relative, entities, unsafe characters, http", arguments: [
        ("/media/foto.jpg", "https://exemplu.ro/media/foto.jpg"),
        ("//cdn.exemplu.ro/foto.jpg", "https://cdn.exemplu.ro/foto.jpg"),
        ("https://cdn.ro/i?u=a&amp;w=900", "https://cdn.ro/i?u=a&w=900"),
        ("https://cdn.ro/poza mea.jpg", "https://cdn.ro/poza%20mea.jpg"),
        ("https://cdn.ro/știre.jpg", "https://cdn.ro/%C8%99tire.jpg"),
        ("https://cdn.ro/deja%20bun.jpg", "https://cdn.ro/deja%20bun.jpg"),
        ("http://cdn.ro/foto.jpg", "https://cdn.ro/foto.jpg"),
        ("https:\\/\\/cdn.ro\\/foto.jpg", "https://cdn.ro/foto.jpg"),
    ])
    func urls(raw: String, expected: String) {
        #expect(ThumbnailExtractor.resolve(raw, base: base)?.absoluteString == expected)
    }

    @Test("Badges, placeholders, pixels and stray text are never thumbnails", arguments: [
        "linkul pozei", "", "data:image/gif;base64,R0lGOD", "https://exemplu.ro/img/1x1.gif", "https://exemplu.ro/pixel.png",
        "https://exemplu.ro/img/google-play.png", "https://exemplu.ro/assets/logo.svg", "https://exemplu.ro/images/placeholder.jpg",
        "https://exemplu.ro/blank.gif", "https://exemplu.ro/", "javascript:void(0)",
    ])
    func rejected(raw: String) {
        #expect(ThumbnailExtractor.resolve(raw, base: base) == nil)
    }

    @Test("Markup order: picture source, srcset, data-src, data-lazy-src, data-original, src")
    func markup() {
        func first(_ html: String) -> String? { ThumbnailExtractor.firstImage(in: html[...], base: base)?.lastPathComponent }
        #expect(first(#"<picture><source srcset="mic.webp 300w, bun.webp 800w"><img src="vechi.jpg"></picture>"#) == "bun.webp")
        #expect(first(#"<img src="/blank.gif" data-src="/a/real.jpg">"#) == "real.jpg")
        #expect(first(#"<img src="data:image/gif;base64,AA" data-lazy-src='/a/lazy.jpg'>"#) == "lazy.jpg")
        #expect(first(#"<img data-original="/a/orig.jpg" src="/a/src.jpg">"#) == "orig.jpg")
        #expect(first(#"<img width="1" height="1" src="/t/track.jpg"><img src="/a/doi.jpg">"#) == "doi.jpg")
        #expect(first(#"<img alt="Google Play" src="/x/y.png"><IMG SRC=/a/neghilimele.jpg>"#) == "neghilimele.jpg")
        #expect(first(#"<video><source src="film.mp4"></video>"#) == nil)
    }

    @Test("Page image: og:image, then twitter:image, then the article's own photo")
    func pages() {
        func image(_ html: String) -> String? { ThumbnailExtractor.pageImage(html: html, baseURL: base)?.lastPathComponent }
        #expect(image(#"<meta property="og:image" content="/a/og.jpg"><meta name="twitter:image" content="/a/tw.jpg">"#) == "og.jpg")
        #expect(image(#"<meta property="og:image" content="/logo.png"><meta name="twitter:image" content="/a/tw.jpg">"#) == "tw.jpg")
        #expect(image(#"<meta name="twitter:image" content="linkul pozei"><img src="/meniu.jpg"><article><img src="/a/corp.jpg"></article>"#) == "corp.jpg")
        #expect(image("<p>fără poză</p>") == nil)
    }

    @Test("Feed images: best media:content, never a badge, video or 1×1")
    func feeds() throws {
        func image(_ body: String) throws -> URL? {
            let xml = """
                <rss xmlns:media="http://search.yahoo.com/mrss/"><channel><item><title>Titlu de știre</title>
                <link>https://www.digi24.ro/stiri/titlu-de-stire-123</link>\(body)</item></channel></rss>
                """
            return FeedItemMapper.articles(from: try RSSParser.parse(Data(xml.utf8)), source: .digi24).first?.imageURL
        }
        #expect(try image("""
            <enclosure url="https://c.ro/enc.jpg" type="image/jpeg"/><media:content url="https://c.ro/mic.jpg" width="150"/>
            <media:content url="https://c.ro/bun.jpg" width="900"/><media:content url="https://c.ro/film.mp4" medium="video"/>
            """)?.lastPathComponent == "bun.jpg")
        #expect(try image(#"<media:thumbnail url="https://c.ro/placeholder.jpg"/><enclosure url="//c.ro/enc.jpg" type="image/jpeg"/>"#)?.absoluteString
            == "https://c.ro/enc.jpg")
        #expect(try image(#"<media:content url="https://c.ro/t.gif" width="1" height="1"/>"#) == nil)
        #expect(try image("<description><![CDATA[<img src='/foto/in-text.jpg'> Text]]></description>")?.absoluteString
            == "https://www.digi24.ro/foto/in-text.jpg")
    }

    @Test("Every built-in outlet's captured feed gives usable https thumbnails", arguments: [NewsSource.digi24, .protv, .observator, .kanald])
    func liveFeeds(source: NewsSource) throws {
        let articles = try Fixture.articles(source)
        let withImage = articles.filter { $0.imageURL?.scheme == "https" }
        #expect(Double(withImage.count) >= Double(articles.count) * 0.9)
    }

    @Test("Hotlink-protected CDNs get their outlet's Referer", arguments: [
        ("https://cdn.knd.ro/a.jpg", "https://www.kanald.ro/"), ("https://img.observatornews.ro/a.jpg", "https://observatornews.ro/"),
        ("https://ivm.antenaplay.ro/a.jpg", "https://observatornews.ro/"), ("https://s.iw.ro/a.jpg", "https://www.digi24.ro/"),
        ("https://altsite.ro/a.jpg", "https://altsite.ro/"), ("https://notiw.ro/a.jpg", "https://notiw.ro/"),
    ])
    func referers(image: String, referer: String) throws {
        let request = ImageRequest.make(try #require(URL(string: image)))
        #expect(request.value(forHTTPHeaderField: "Referer") == referer)
        #expect(request.value(forHTTPHeaderField: "Accept")?.hasPrefix("image/") == true)
    }

    @Test("Negative cache: permanent failures last hours, transient ones minutes, size is bounded")
    func negativeCache() {
        var cache = NegativeCache<Int>(capacity: 3)
        let now = Date(timeIntervalSince1970: 1_000)
        cache.insert(1, permanent: true, now: now)
        cache.insert(2, permanent: false, now: now)
        #expect(cache.contains(1, now: now.addingTimeInterval(3600)))
        #expect(cache.contains(2, now: now.addingTimeInterval(60)))
        #expect(!cache.contains(2, now: now.addingTimeInterval(180)))
        for key in 3...20 { cache.insert(key, permanent: true, now: now) }
        #expect((1...20).count { cache.contains($0, now: now) } <= 3)
    }

    @Test("Resolver: a broken thumbnail is replaced once by the page's image; a page without one is not re-read")
    func resolver() async throws {
        actor Client: HTTPFetching {
            var reads = 0
            func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
                reads += 1
                let html = url.path().contains("fara") ? "<p>text</p>" : #"<meta property="og:image" content="https://c.ro/og.jpg">"#
                return .data(Data(html.utf8), HTTPValidators())
            }
        }
        let client = Client()
        let resolver = ArticleImageResolver(client: client)
        let article = try #require(URL(string: "https://e.ro/cu-poza")), bare = try #require(URL(string: "https://e.ro/fara-poza"))
        #expect(await resolver.imageURL(forArticle: article, replacing: URL(string: "https://c.ro/stricat.jpg"))?.lastPathComponent == "og.jpg")
        #expect(await resolver.imageURL(forArticle: article, replacing: URL(string: "https://c.ro/og.jpg")) == nil)
        #expect(await resolver.imageURL(forArticle: bare) == nil)
        #expect(await resolver.imageURL(forArticle: bare) == nil)
        #expect(await client.reads == 2)
    }
}

@Suite("Homepage cards that print the picture before the link")
struct ImageFirstCardTests {
    private func card(_ id: Int, _ title: String, image: String, alt: String = "") -> String {
        """
        <article><img alt="\(alt)" src="data:image/gif;base64,R0lGOD" data-srcset="\(image) 350w">
        <h3><a href="https://www.kanald.ro/\(title)-\(id)">\(title)</a></h3></article>
        """
    }

    @Test("Each card keeps its own picture; one that cannot be tied to its article is left out")
    func ownPictures() {
        let base = "https://cdn.knd.ro/media/521/2862/1792"
        let html = [
            card(20_552_801, "prima-stire-despre-buget", image: "\(base)/20552801/1/a.jpg"),
            card(20_552_802, "a-doua-stire-despre-vreme", image: "\(base)/20552802/1/b.jpg"),
            card(20_552_803, "a-treia-stire-despre-trafic", image: "https://cdn.knd.ro/media/altceva/c.jpg"),
            card(20_552_804, "a-patra-stire-despre-sport", image: "\(base)/20552804/1/d.jpg"),
        ].joined()
        let images = HomepageImageParser.images(html: html, source: .kanald)
        #expect(images["prima-stire-despre-buget-20552801"]?.lastPathComponent == "a.jpg")
        #expect(images["a-doua-stire-despre-vreme-20552802"]?.lastPathComponent == "b.jpg")
        #expect(images["a-treia-stire-despre-trafic-20552803"] == nil)
        #expect(images["a-patra-stire-despre-sport-20552804"]?.lastPathComponent == "d.jpg")
    }
}
