import Foundation
import Testing
@testable import StiriCore

/// Regressions for what the December 2026 live audit found (markup copied from the real pages).
@Suite("Rich content and live parser fixes")
struct RichContentTests {
    static let one = "Guvernul a aprobat sâmbătă noul pachet de măsuri fiscale, după o ședință care a durat aproape opt ore, au declarat surse oficiale."
    static let two = "Ministrul Finanțelor a explicat că măsurile vor intra în vigoare de la 1 ianuarie și vor afecta companiile mari din energie."

    static func extract(_ body: String, url: String = "https://www.g4media.ro/o-stire.html", head: String = "", bodyClass: String = "") throws -> ExtractedArticle {
        ArticleExtractor.extract(html: """
        <html><head><meta property="og:title" content="Titlu">\(head)</head><body class="\(bodyClass)">\(body)</body></html>
        """, url: try #require(URL(string: url)))
    }

    static func entry(_ inner: String) -> String { "<div class=\"entry-content\"><p>\(one)</p>\(inner)<p>\(two)</p></div>" }

    // MARK: Tables

    @Test("Paragraphs alike except for their figures are all kept; a true repeat is not")
    func similarParagraphs() {
        let forecast = [("Iași", 9), ("Cluj", 12), ("Arad", 14)].map { ArticleBlock.paragraph("La \($0) se vor înregistra mâine la prânz cel mult \($1) grade, potrivit prognozei meteorologilor.") }
        #expect(ReaderCleanup.droppingRepeats(forecast) == forecast)
        #expect(ReaderCleanup.droppingRepeats([forecast[0], forecast[0]]) == [forecast[0]])
    }

    @Test("A data table keeps its header and every cell; spans and spacer columns are normalised")
    func tables() throws {
        let article = try Self.extract(Self.entry("""
        <figure class="wp-block-table"><table><thead><tr><th>Partid</th><th></th><th>Procent</th></tr></thead><tbody>
        <tr><td rowspan="2">PSD</td><td></td><td>23,1%</td></tr><tr><td></td><td>21,9%</td></tr><tr><td colspan="2">USR</td><td>12%</td></tr>
        </tbody></table><figcaption>Rezultate parțiale</figcaption></figure>
        """))
        #expect(article.blocks.contains(.table(headers: ["Partid", "Procent"], rows: [["PSD", "23,1%"], ["PSD", "21,9%"], ["USR", "12%"]])))
        #expect(article.blocks.contains(.paragraph("Rezultate parțiale")))

        // Bold first row = header, no <th> needed (Economedia); without one the header is empty.
        let bold = try Self.extract(Self.entry("<table><tr><td><b>An</b></td><td><strong>PIB</strong></td></tr><tr><td>2025</td><td>1%</td></tr></table>"))
        #expect(bold.blocks.contains(.table(headers: ["An", "PIB"], rows: [["2025", "1%"]])))
        let plain = try Self.extract(Self.entry("<table><tr><td>Ana</td><td>#4</td></tr><tr><td>Ion</td><td>#9</td></tr></table>"))
        #expect(plain.blocks.contains(.table(headers: [], rows: [["Ana", "#4"], ["Ion", "#9"]])))
    }

    @Test("A layout table is read as text, not as data")
    func layoutTable() throws {
        let article = try Self.extract(Self.entry("<table><tr><td><p>Un paragraf pus într-un tabel doar pentru așezarea în pagină.</p></td></tr></table>"))
        #expect(article.blocks.contains(.paragraph("Un paragraf pus într-un tabel doar pentru așezarea în pagină.")))
        #expect(!article.blocks.contains { if case .table = $0 { true } else { false } })
    }

    // MARK: Embeds

    static func card(_ article: ExtractedArticle) -> (EmbedPlatform, String, String, String)? {
        for case .embedCard(let platform, let title, let excerpt, let url) in article.blocks {
            return (platform, title, excerpt, url.absoluteString)
        }
        return nil
    }

    @Test("Social posts become static cards", arguments: [
        ("""
         <blockquote class="twitter-tweet"><p lang="en">Victory is a State of Mind. <a href="https://t.co/AU9kPyI2wL">pic.twitter.com/AU9kPyI2wL</a></p>
         &mdash; Louis Vuitton (@LouisVuitton) <a href="https://twitter.com/LouisVuitton/status/1594020176319873024?ref_src=twsrc%5Etfw">November 19, 2022</a></blockquote>
         """, EmbedPlatform.x, "Louis Vuitton (@LouisVuitton)", "Victory is a State of Mind.", "https://twitter.com/LouisVuitton/status/1594020176319873024"),
        ("""
         <blockquote class="instagram-media" data-instgrm-permalink="https://www.instagram.com/p/DJn2tTdsJAM/?utm_source=ig_embed"><div>View this post on Instagram</div>
         <p><a href="https://www.instagram.com/p/DJn2tTdsJAM/?utm_source=ig_embed">A post shared by Dan Negru (@negru_dan)</a></p></blockquote>
         """, .instagram, "Dan Negru (@negru_dan)", "", "https://www.instagram.com/p/DJn2tTdsJAM/"),
        ("""
         <blockquote class="tiktok-embed" cite="https://www.tiktok.com/@theorose_sttory/video/7167450953564572933"><section>
         <a href="https://www.tiktok.com/@theorose_sttory?refer=embed">@theorose_sttory</a> <p>&nbsp;</p></section></blockquote>
         """, .tiktok, "@theorose_sttory", "", "https://www.tiktok.com/@theorose_sttory/video/7167450953564572933"),
        ("""
         <div class="article-embed social-embed"><iframe src="https://www.facebook.com/plugins/post.php?href=https%3A%2F%2Fwww.facebook.com%2FSenatulRomaniei%2Fposts%2F12345&width=500"></iframe></div>
         """, .facebook, "Postare pe Facebook · SenatulRomaniei", "", "https://www.facebook.com/SenatulRomaniei/posts/12345"),
    ])
    func embeds(markup: String, platform: EmbedPlatform, title: String, excerpt: String, url: String) throws {
        let article = try Self.extract(Self.entry(markup))
        let card = try #require(Self.card(article))
        #expect(card.0 == platform)
        #expect(card.1 == title)
        #expect(card.2 == excerpt)
        #expect(card.3 == url)
        // The post is not repeated as a quote, and the text around it survives.
        #expect(!article.blocks.contains { if case .quote = $0 { true } else { false } })
        #expect(article.blocks.first == .paragraph(Self.one) && article.blocks.last == .paragraph(Self.two))
    }

    @Test("The clip already playing at the top is not repeated; the others are cards")
    func mainVideo() throws {
        let article = try Self.extract(Self.entry("""
        <p><iframe src="https://www.youtube.com/embed/V8SWddOrl_A?rel=1"></iframe></p>
        <figure class="wp-block-embed is-type-video"><iframe title="Interviul integral" src="https://www.youtube.com/embed/GhYeSgMwGhg"></iframe></figure>
        """))
        #expect(article.video != nil)
        let cards = article.blocks.filter { if case .embedCard = $0 { true } else { false } }
        let url = try #require(URL(string: "https://www.youtube.com/watch?v=GhYeSgMwGhg"))
        #expect(cards == [.embedCard(platform: .youtube, title: "Interviul integral", excerpt: "", url: url)])
    }

    @Test("Ad frames, maps and follow-our-page boxes are not posts")
    func notEmbeds() throws {
        for link in ["https://www.facebook.com/plugins/page.php?href=https%3A%2F%2Fwww.facebook.com%2Fdigi24", "https://www.google.com/maps/embed?pb=1",
                     "https://www.facebook.com/digi24", "https://x.com/digi24", "https://evil.example/youtube.com/embed/V8SWddOrl_A"] {
            #expect(EmbedExtractor.target(try #require(URL(string: link))) == nil, "\(link)")
        }
    }

    // MARK: Callouts

    @Test("An information box in the text is kept; a promo aside is not")
    func callouts() throws {
        let article = try Self.extract(Self.entry("""
        <aside class="info-box"><h4>Numere utile</h4><p>112 pentru urgențe.</p><p>0800 800 358, linia ANSVSA.</p></aside>
        <aside class="promo-box"><p>Descarcă aplicația noastră gratuită din App Store chiar acum.</p></aside>
        """))
        #expect(article.blocks == [.paragraph(Self.one), .callout(title: "Numere utile", lines: ["112 pentru urgențe.", "0800 800 358, linia ANSVSA."]),
                                   .paragraph(Self.two)])
    }

    // MARK: Hero photo

    @Test("The same photo is recognised behind resizers, size suffixes and proxies", arguments: [
        ("https://hotnews.ro/wp-content/uploads/2025/10/ID317416_INQUAM-e1770406281220.jpg", "https://hotnews.ro/wp-content/uploads/2025/10/ID317416_INQUAM-1024x576.jpg?resize=800"),
        ("https://www.economedia.ro/wp-content/uploads/2026/10/lavinia-scaled.jpg",
         "https://media.economedia.ro/xn4luS1r=/900x900/smart/filters:format(webp)/https%3A%2F%2Fwww.economedia.ro%2Fwp-content%2Fuploads%2F2026%2F10%2Flavinia-1024x1024.jpg"),
        ("https://ivm.antenaplay.ro/thumbs/observatornews/2026/12/20/abc123.jpg",
         "https://img.observatornews.ro/?u=https%3A%2F%2Fivm.antenaplay.ro%2Fthumbs%2Fobservatornews%2F2026%2F12%2F20%2Fabc123.jpg&w=1200&h=630&c=1"),
        ("https://cdn.knd.ro/media/521/20552842/1/andreea1.jpg", "https://cdn.knd.ro/media/521/20552842/1/andreea1.jpg?width=667&height=667"),
        ("https://stirileprotv.ro/img/2026/12/20/141505/radu-dragusin.jpg?fm=jpg&q=80&w=1280", "https://stirileprotv.ro/img/2026/12/20/141505/radu-dragusin.jpg?w=640"),
    ])
    func sameImage(a: String, b: String) throws {
        #expect(ImageIdentity.same(try #require(URL(string: a)), try #require(URL(string: b))))
    }

    /// `s.iw.ro/gateway/g/<base64>`: the size is inside the base64 text, so the URLs share nothing.
    static func digiURL(_ file: String, width: Int) throws -> URL {
        let query = "fileSource=http%3A%2F%2Fstorage08transcoder.rcs-rds.ro%2Fstorage%2F2026%2F11%2F11%2F\(file).jpg&w=\(width)&h=630&hash=ab"
        var encoded = Data(query.utf8).base64EncodedString().replacing("=", with: "")
        encoded.insert("/", at: encoded.index(encoded.startIndex, offsetBy: 32))
        return try #require(URL(string: "https://s.iw.ro/gateway/g/\(encoded).thumb.jpg"))
    }

    @Test("Digi24 gateway photos are compared by the file they carry")
    func digiGateway() throws {
        #expect(ImageIdentity.same(try Self.digiURL("3063296_kushner", width: 1200), try Self.digiURL("3063296_kushner", width: 780)))
        #expect(!ImageIdentity.same(try Self.digiURL("3063296_kushner", width: 1200), try Self.digiURL("3073059_putin", width: 1200)))
    }

    @Test("Different photos are never merged")
    func differentImages() throws {
        for (a, b) in [("https://cdn.knd.ro/media/1/calendar-ortodox-80-2.jpg", "https://cdn.knd.ro/media/1/calendar-ortodox-3-2.jpg"),
                       ("https://x.ro/2025/image.jpg", "https://x.ro/2026/image.jpg")] {
            #expect(!ImageIdentity.same(try #require(URL(string: a)), try #require(URL(string: b))), "\(a)")
        }
    }

    @Test("The lead photo and a repeated body photo render once; a photo run becomes one gallery")
    func heroOnce() throws {
        let photos = (1...5).map { "<p><img src=\"https://www.g4media.ro/wp-content/uploads/2025/09/WhatsApp-Image-2025-09-08-\($0).jpeg\"></p>" }.joined()
        let article = try Self.extract(
            Self.entry("""
            <img src="https://www.g4media.ro/wp-content/uploads/2026/12/sedinta-guvern-1024x576.jpg">
            <figure><img src="https://www.g4media.ro/wp-content/uploads/2026/12/protest-piata.jpg?w=800"></figure><p>Piața Victoriei. Sursa foto: Inquam Photos</p>
            <p>Protestatarii s-au adunat în fața Guvernului.</p>
            <figure><img src="https://www.g4media.ro/wp-content/uploads/2026/12/protest-piata-300x200.jpg"></figure>\(photos)
            """),
            head: "<meta property=\"og:image\" content=\"https://www.g4media.ro/wp-content/uploads/2026/12/sedinta-guvern-scaled.jpg\">")
        let images = article.blocks.compactMap { block -> String? in
            if case .image(let url, let caption) = block { url.lastPathComponent + "|" + (caption ?? "") } else { nil }
        }
        #expect(images == ["protest-piata.jpg|Piața Victoriei."])
        #expect(article.photosOutsideText.count == 5)
        #expect(!article.gallery.contains { $0.lastPathComponent.contains("sedinta") })
    }

    // MARK: Live parser fixes

    @Test("Agerpres: one <p> with <br><br> separators is a full article, without related links or credit")
    func agerpres() throws {
        let article = try Self.extract("""
        <div class="mx-auto pt-3"><p>\(Self.one)<br /><br />\(Self.two) AGERPRES/(AS - redactor: Mariana Nica, editor: Ion Pop, editor online: Ana Ene)<br /><br />
        Citiţi şi:<br /><br />* O altă știre fără legătură<br /><br />* Încă o știre fără legătură</p></div><div class="mx-auto pt-3">Afisari: 12</div>
        """, url: "https://agerpres.ro/economic/2026/12/20/bursa--1624226")
        #expect(article.method == .sourceRules)
        #expect(article.blocks == [.paragraph(Self.one), .paragraph(Self.two)])
    }

    @Test("A slug in <body class> never wipes the page")
    func bodyClass() throws {
        let article = try Self.extract("<div class=\"article-single-content\"><p>\(Self.one)</p><p>\(Self.two)</p></div>",
                                       url: "https://hotnews.ro/sondaj-inscop-2000001", bodyClass: "single postid-1 un-sondaj-social-share-comment")
        #expect(article.blocks == [.paragraph(Self.one), .paragraph(Self.two)])
        // A subscriber-only body stays closed: only the public summary is shown.
        let premium = ArticleExtractor.extract(
            html: "<html><body><div class=\"article-single-content hn-paywall\"><p>\(Self.one)</p><p>\(Self.two)</p></div></body></html>",
            url: try #require(URL(string: "https://hotnews.ro/premium-1")), fallbackSummary: "Rezumat public")
        #expect(premium.blocks == [.paragraph("Rezumat public")])
    }

    @Test("Kanal D: link text stays in the sentence and an ad cannot cut a paragraph in two")
    func kanalD() throws {
        let article = try Self.extract("""
        <div class="article-body entry-content"><p>În ediția de duminică a emisiunii „<a class="content-related" href="/x">Casa iubirii</a>”, prezentată de Andreea Mantea,
        <div class="ads_teads"></div><script>1</script>concurenții au aflat rezultatul final de la <a class="content-related" href="/y">producător</a> în direct.</p><p>\(Self.two)</p></div>
        """, url: "https://www.kanald.ro/casa-iubirii-1")
        #expect(article.blocks == [
            .paragraph("În ediția de duminică a emisiunii „Casa iubirii”, prezentată de Andreea Mantea, concurenții au aflat rezultatul final de la producător în direct."),
            .paragraph(Self.two),
        ])
    }

    @Test("A lead repeated by the first paragraph is shown once; a table of contents is not a list")
    func repeats() throws {
        let article = try Self.extract("""
        <div class="article-content__lead">\(Self.one)</div><div class="article-content__text"><ul><li>Ce urmează</li><li>Vot final în plen</li></ul>
        <p>\(Self.one.dropLast()), transmite Agerpres.</p><h2>Ce urmează</h2><p>\(Self.two)</p></div>
        """, url: "https://stirileprotv.ro/stiri/x.html")
        #expect(article.blocks == [.paragraph(Self.one.dropLast() + ", transmite Agerpres."), .listItem("Vot final în plen"),
                                   .heading("Ce urmează"), .paragraph(Self.two)])
        #expect(ReaderCleanup.droppingRepeats([.paragraph(Self.one), .paragraph(Self.one.dropLast() + ", transmite Agerpres.")]).count == 1)
        #expect(ReaderCleanup.droppingRepeats([.paragraph(Self.one), .paragraph(Self.two)]).count == 2)
    }

    @Test("Newer promo lines and broken captions are dropped")
    func boilerplate() {
        for line in ["Adaugă-ne ca sursă preferată în Google", "Urmărește Economedia în Google Discover",
                     "Setarile tale privind cookie-urile nu permit afisarea continutul din aceasta sectiune.", "Citiţi şi: o altă știre",
                     "Program disponibil prin retransmisia integrală și nealterată a canalelor TVR conform regulilor must-carry."] {
            #expect(ReaderCleanup.cleanText(line) == nil, "kept: \(line)")
        }
        #expect(ReaderCleanup.clean([.paragraph(Self.one), .paragraph("San Francisco. Sursa foto: arhivă personală")]) == [.paragraph(Self.one)])
    }

    @Test("Page dates: Digi24 without zone, Kanal D without seconds", arguments: ["2026-12-20 16:15:00", "2026-12-20T16:15+02:00", "2026-12-20T16:15:00+0200"])
    func pageDates(stamp: String) throws {
        let article = try Self.extract(Self.entry(""), head: "<meta property=\"article:published_time\" content=\"\(stamp)\">")
        #expect(article.publishedAt == RomanianDateParser.date(from: "2026-12-20T16:15:00+02:00"))
    }

    @Test("A day taken from the URL is never an exact hour")
    func urlDay() throws {
        let html = "<a href=\"https://agerpres.ro/politica/2026/12/20/un-titlu-suficient-de-lung--1624226\">Un titlu suficient de lung pentru o știre</a>"
        let items = HomepageFeedParser.items(html: html, source: .agerpres)
        let feed = try #require(FeedItemMapper.articles(from: items, source: .agerpres).first)
        #expect(feed.datePrecision == .day)
        let listed = try #require(ArticleListingParser.articles(from: ArticleListingParser.items(html: html, source: .agerpres), source: .agerpres).first)
        #expect(listed.datePrecision == .day)
        // A printed stamp uses the offset of its own day, summer time included.
        #expect(HomepageFeedParser.stampDate(in: "14-07-2026 10:30") == "2026-07-14T07:30:00Z")
    }

    @Test("HotNews posts whose date_gmt is really local time are not shown two hours late")
    func hotNewsDates() throws {
        func article(_ date: String, _ gmt: String, _ source: NewsSource) throws -> Article {
            let json = "[{\"link\":\"https://hotnews.ro/a-1\",\"title\":{\"rendered\":\"Titlu\"},\"date\":\"\(date)\",\"date_gmt\":\"\(gmt)\"}]"
            return try #require(WordPressPostsParser.articles(from: Data(json.utf8), source: source).first)
        }
        let local = RomanianDateParser.date(from: "2022-11-20T21:47:10+02:00")
        #expect(try article("2022-11-20T21:47:10", "2022-11-20T21:47:10", .hotnews).publishedAt == local)
        #expect(try article("2022-11-20T21:47:10", "2022-11-20T19:47:10", .hotnews).publishedAt == local)
    }

    @Test("A section name is a desk byline, not a journalist")
    func sectionBylines() {
        for name in ["Politic", "Esențial", "Internațional"] { #expect(AuthorNormalizer.isDesk(name), "\(name)") }
        #expect(!AuthorNormalizer.isDesk("Ramona Ciobanu"))
        #expect(AuthorNormalizer.best(["Politic", "Ramona Ciobanu"]) == "Ramona Ciobanu")
    }

    @Test("Find in article reads table cells and cards; new blocks survive the cache")
    func findAndCodable() throws {
        let url = try #require(URL(string: "https://x.com/a/status/1"))
        let blocks: [ArticleBlock] = [.table(headers: ["Oraș", "Voturi"], rows: [["Iași", "1.200"]]),
                                      .callout(title: "Știați că", lines: ["Iașul a votat masiv."]),
                                      .embedCard(platform: .x, title: "Ana (@ana)", excerpt: "Salut, Iași", url: url)]
        let matches = ArticleTextFinder.find("iasi", in: ArticleTextFinder.segments(title: "T", blocks: blocks))
        #expect(matches.map(\.segment) == [.block(0), .block(2)])
        #expect(try JSONDecoder().decode([ArticleBlock].self, from: JSONEncoder().encode(blocks)) == blocks)
    }
}
