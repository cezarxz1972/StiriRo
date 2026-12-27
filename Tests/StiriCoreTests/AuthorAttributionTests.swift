import Foundation
import Testing
@testable import StiriCore

/// Bylines as the six outlets print them (live pages checked December 2026).
@Suite("Author and reporter attribution")
struct AuthorAttributionTests {
    static let digi24 = URL(string: "https://www.digi24.ro/stiri/externe/macron-2633479")!

    @Test("Digi24: initials link → name from the /autor/ slug; numeric cXense id rejected")
    func digi24Initials() {
        let html = """
        <meta property="cXenseParse:author" content="717"/>
        <p>Data publicării: 31.12.2023 22:52</p><div class="entry">…</div>
        <div class="author-meta">Editor : <a href="https://www.digi24.ro/autor/maria-isopescu">M.I.</a></div>
        """
        #expect(AuthorExtractor.author(html: html, url: Self.digi24) == "Maria Isopescu")
    }

    @Test("Observator: the link's title attribute names the editor behind the initials")
    func observatorTitle() {
        let html = #"<div class="headline-author">Editor <a href="https://observatornews.ro/autori/iulia-iancu-id133.html" title="Iulia Iancu">I.I.</a></div>"#
        #expect(AuthorExtractor.author(html: html, url: URL(string: "https://observatornews.ro/politic/x-670311.html")!) == "Iulia Iancu")
    }

    @Test("Știrile ProTV: JSON-LD Person array and the 'autor' link")
    func proTV() {
        let jsonLD = #"<script type="application/ld+json">{"@type":"NewsArticle","author":[{"@type":"Person","name":"Electra Ghiza","url":"https://stirileprotv.ro/autor/electra-ghiza/"}]}</script>"#
        #expect(AuthorExtractor.author(html: jsonLD, url: URL(string: "https://stirileprotv.ro/stiri/a.html")!) == "Electra Ghiza")
        let link = #"<p>autor <a href="https://stirileprotv.ro/autor/alexandru-toader/">Alexandru Toader</a></p>"#
        #expect(AuthorExtractor.author(html: link, url: URL(string: "https://stirileprotv.ro/stiri/a.html")!) == "Alexandru Toader")
    }

    @Test("Agerpres: the credit line beats the 'agerpres.ro' desk meta; reporter before editor")
    func agerpresCredit() {
        let url = URL(string: "https://agerpres.ro/economic/2026/12/13/fort--1621956")!
        let editorOnly = #"<meta name="author" content="agerpres.ro"><p>AGERPRES/(AS - editor: Mariana Nica , editor online: Andreea Preda)</p>"#
        #expect(AuthorExtractor.author(html: editorOnly, url: url) == "Mariana Nica")
        let reporter = #"<meta name="author" content="agerpres.ro"><p>AGERPRES/(A - autor: Ion Popescu, editor: Maria Ionescu, editor online: Ana Pop)</p>"#
        #expect(AuthorExtractor.author(html: reporter, url: url) == "Ion Popescu")
        #expect(AuthorExtractor.author(html: #"<meta name="author" content="agerpres.ro">"#, url: url) == "agerpres.ro")
        let semicolon = #"<p>AGERPRES/(AS - autor: George Coman; editor: Mariana Nica, editor online: Anda Badea)</p>"#
        #expect(AuthorExtractor.author(html: semicolon, url: url) == "George Coman")
    }

    @Test("HotNews: a story signed by the desk is not signed by its section")
    func hotNewsSection() {
        let paragraph = String(repeating: "<p>Indicii bursei au închis pe plus, pe fondul unei lichidități modeste.</p>", count: 6)
        let html = """
        <meta name="parsely-author" content="Redactia Hotnews" /><main class="post-761096 category-burse autori-userid-4"><a href="https://hotnews.ro/c/burse">Burse</a>
        <h1>Analiza WBS</h1><a href="https://hotnews.ro/autor/redactia-hotnews-4">Redactia Hotnews</a>\(paragraph)</main>
        """
        #expect(AuthorExtractor.author(html: html, url: URL(string: "https://hotnews.ro/x-761096")!) == "Redactia Hotnews")
        // A small box around the name is still read.
        #expect(AuthorExtractor.author(html: #"<div class="box-autor">Text de <a href="/echipa/12">Ana Pop</a></div>"#, url: URL(string: "https://exemplu.ro/x")!) == "Ana Pop")
    }

    @Test("Kanal D: a story signed with initials does not take the name on another story's card")
    func initialsOnly() {
        let card = #"<div class="card"><a href="/alta-stire-2">Altă știre</a><a class="author-name" href="/autor/diana-bostan/">Diana Bostan</a></div>"#
        let html = #"<meta property="article:author" content=" R.V."><h1>Cutremur</h1><p>Autor: <a href="/autor/r.v./">R.V.</a></p>"# + card
        let url = URL(string: "https://www.kanald.ro/cutremur-20022939")!
        #expect(AuthorExtractor.author(html: html, url: url) == "R.V.")
        #expect(AuthorExtractor.author(html: html.replacing("R.V.", with: "D.B."), url: url) == "Diana Bostan")
        // Menus and side columns name others.
        let menu = #"<nav><a href="/autor/ion-pop/">Ion Pop</a></nav><aside><a href="/autor/ana-ene/">Ana Ene</a></aside><p>de <a href="/autor/diana-bostan/">D.B.</a></p>"#
        #expect(AuthorExtractor.linkAuthors(html: menu) == ["Diana Bostan"])
    }

    @Test("Kanal D and HotNews meta tags")
    func metas() {
        #expect(AuthorExtractor.author(html: #"<meta property="article:author" content=" Cristina Mocanu">"#,
                                       url: URL(string: "https://www.kanald.ro/x-20552473")!) == "Cristina Mocanu")
        #expect(AuthorExtractor.author(html: #"<meta name="parsely-author" content="Ana Teșcan" />"#,
                                       url: URL(string: "https://hotnews.ro/x-1")!) == "Ana Teșcan")
    }

    @Test("JSON-LD @graph author reference and multi-author arrays")
    func jsonLDShapes() {
        let reference = """
        <script type="application/ld+json">{"@graph":[{"@type":"NewsArticle","author":{"@id":"https://x.ro/#/person/1"}},
        {"@type":"Person","@id":"https://x.ro/#/person/1","name":"Andrei Luca"}]}</script>
        """
        #expect(AuthorExtractor.author(html: reference, url: URL(string: "https://x.ro/a")!) == "Andrei Luca")
        let several = #"<script type="application/ld+json">{"@type":"NewsArticle","author":[{"name":"Ion Popescu"},{"name":"Maria Ionescu"},{"name":"Redacția"}]}</script>"#
        #expect(AuthorExtractor.author(html: several, url: URL(string: "https://x.ro/a")!) == "Ion Popescu, Maria Ionescu")
    }

    @Test("Live fixtures: Digi24 initials resolve, Observator keeps its named byline")
    func fixtures() throws {
        let digi = try Fixture.string("article_digi.html")
        #expect(AuthorExtractor.author(html: digi, url: Self.digi24) == "Alexandru Costea")
        let obs = try Fixture.string("article_obs.html")
        #expect(AuthorExtractor.author(html: obs, url: URL(string: "https://observatornews.ro/x-1.html")!) == "Iulia Pop")
    }

    @Test("Romanian byline prefixes, trailing dates and pipes are stripped", arguments: [
        ("Autor: Ana Ionescu", "Ana Ionescu"), ("Reporter: Ion Pop | 12.12.2026", "Ion Pop"),
        ("Corespondent: Mihai Dobre", "Mihai Dobre"), ("Scris de Elena Stan", "Elena Stan"),
        ("De Ion Popescu", "Ion Popescu"), ("de către Vlad Ene", "Vlad Ene"), ("Editor : Maria Isopescu", "Maria Isopescu"),
        ("Redactor online: Andreea Preda", "Andreea Preda"), ("Ion Pop, 5 decembrie 2023 14:20", "Ion Pop"),
    ])
    func prefixes(raw: String, expected: String) {
        #expect(AuthorNormalizer.normalize(raw) == expected)
    }

    @Test("Ids, initials, desks and slugs")
    func normalizer() {
        #expect(AuthorNormalizer.normalize("717") == nil)
        #expect(AuthorNormalizer.normalize("c0d5469e40") == nil)
        #expect(AuthorNormalizer.isInitials("M.I."))
        #expect(!AuthorNormalizer.isInitials("Ion Pop"))
        #expect(AuthorNormalizer.name(fromAuthorSlug: "iulia-iancu-id133.html") == "Iulia Iancu")
        #expect(AuthorNormalizer.name(fromAuthorSlug: "maria-isopescu") == "Maria Isopescu")
        for desk in ["Redacția Digi24", "Știrile ProTV", "Observator", "agerpres.ro", "Kanal D", "Redactia Hotnews", "Redacția"] {
            #expect(AuthorNormalizer.isDesk(desk), "\(desk)")
        }
        #expect(AuthorNormalizer.best(["Redacția Digi24", "M.I.", "Maria Isopescu"]) == "Maria Isopescu")
        #expect(AuthorNormalizer.best(["Redacția Digi24", "M.I."]) == "M.I.")
        #expect(AuthorNormalizer.split("Ion Popescu, Maria Ionescu") == ["Ion Popescu", "Maria Ionescu"])
        #expect(AuthorNormalizer.split("Ion Pop și Ana Ene") == ["Ion Pop", "Ana Ene"])
    }

    @Test("Author search: diacritics, case, middle initials and co-authors never drop a match")
    func authorMatching() {
        #expect(AuthorFilter.matches("Adriana Ștere", name: "adriana stere"))
        #expect(AuthorFilter.matches("Ion C. Popescu", name: "Ion Popescu"))
        #expect(AuthorFilter.matches("Ion Popescu, Maria Ionescu", name: "Maria Ionescu"))
        #expect(!AuthorFilter.matches("Ion Popescu", name: "Ioana Popescu"))
        let article = Article(id: "a", source: .digi24, title: "Ceva", summary: "", url: URL(string: "https://www.digi24.ro/a-1")!,
                              imageURL: nil, publishedAt: .now, category: .actualitate, rawCategory: nil, isNoise: false, author: "Adriana Ștere")
        #expect(SearchMatcher.matches(article, query: SearchQuery(text: "Adriana Stere", mode: .author)))
        #expect(SearchMatcher.matches(article, query: SearchQuery(text: "stere", mode: .author)))
    }

    @Test("Date + reporter queries keep the name as the day's filter")
    func dateAndReporter() throws {
        let query = try #require(DateQueryParser.parse("5 dec 2023 Adriana Stere"))
        #expect(query.day == CalendarDay(year: 2023, month: 12, day: 5))
        #expect(query.keywords == "Adriana Stere")
        let byline = Article(id: "b", source: .hotnews, title: "Guvernul a aprobat bugetul", summary: "", url: URL(string: "https://hotnews.ro/b-1")!,
                             imageURL: nil, publishedAt: .now, category: .actualitate, rawCategory: nil, isNoise: false, author: "Adriana Ștere")
        #expect(SearchMatcher.matches(byline, query: SearchQuery(text: query.keywords)))
    }

    // MARK: Author archives

    @Test("Author archive URLs (verified: Digi24 /autor/<slug>?p=N, ProTV /autor/<slug>/?page=N)")
    func archiveURLs() {
        func url(_ source: NewsSource, _ name: String, page: Int) -> String? {
            let plan = ArchivePlanner.plan(source: source, query: SearchQuery(text: name, mode: .author))
            guard let route = plan.routes.first(where: { $0.author != nil }), case .listing(let listing) = route.kind else { return nil }
            return listing.endpoints(page).first?.url.absoluteString
        }
        #expect(url(.digi24, "Maria Isopescu", page: 2) == "https://www.digi24.ro/autor/maria-isopescu?p=2")
        #expect(url(.protv, "Alexandru Toader", page: 1) == "https://stirileprotv.ro/autor/alexandru-toader/")
        #expect(url(.protv, "Alexandru Toader", page: 2) == "https://stirileprotv.ro/autor/alexandru-toader/?page=2")
        #expect(url(.digi24, "Ștefan Țăranu", page: 1) == "https://www.digi24.ro/autor/stefan-taranu")
        #expect(url(.kanald, "Laura Macovei", page: 3) == "https://www.kanald.ro/autor/laura-macovei/?page=3")
        // A surname alone names nobody's page.
        #expect(url(.digi24, "Popescu", page: 1) == nil)
    }

    @Test("HotNews author search: the autori term from a matching Parse.ly byline, then that journalist's posts")
    func hotNewsAuthor() async throws {
        let lookup = """
        [{"id":1,"autori":[6045],"parsely":{"meta":{"author":[{"name":"Adelina Mărăcine"}]}}},
         {"id":2,"autori":[6041],"parsely":{"meta":{"author":[{"name":"Adrian Ilie"}]}}}]
        """
        #expect(ArchiveSearchProvider.hotNewsAuthorTerm(in: Data(lookup.utf8), name: "adrian ilie") == 6041)
        #expect(ArchiveSearchProvider.hotNewsAuthorTerm(in: Data(lookup.utf8), name: "Ion Pop") == nil)
        let posts = """
        [{"date":"2026-12-10T22:55:40","date_gmt":"2026-12-10T20:55:40","link":"https://hotnews.ro/a-2428590","title":{"rendered":"Primul articol al lui Adrian"},
          "excerpt":{"rendered":""},"parsely":{"meta":{"author":[{"name":"Adrian Ilie"}]}}}]
        """
        let stub = RouteStub { url in
            if url == ArchiveSearchProvider.hotNewsAuthorLookupURL(name: "Adrian Ilie")?.absoluteString { return (200, Data(lookup.utf8)) }
            if url == ArchiveSearchProvider.hotNewsAuthorPostsURL(termID: 6041, page: 1)?.absoluteString { return (200, Data(posts.utf8)) }
            return nil
        }
        let service = ArchiveSearchService(client: stub, perSourceTimeout: .seconds(2), health: SourceHealthTracker())
        let articles = await service.fetchPage(source: .hotnews, query: "Adrian Ilie", page: 1, mode: .author)
        #expect(articles?.map(\.author) == ["Adrian Ilie"])
        // The term id is cached: page 2 needs no second lookup.
        _ = await service.fetchPage(source: .hotnews, query: "Adrian Ilie", page: 2, mode: .author)
        #expect(stub.requests(containing: "per_page=30").count == 1)
    }

    @Test("Digi24 author page results carry the journalist's name")
    func digi24AuthorPage() async throws {
        let page = """
        <html><body>
        <article class="article"><h2 class="article-title"><a href="https://www.digi24.ro/stiri/externe/cum-sunt-atrasi-baietii-in-capcana-manosferei-4073443">Cum sunt atrași băieții în capcana manosferei</a></h2></article>
        <article class="article"><h2 class="article-title"><a href="https://www.digi24.ro/stiri/actualitate/dormeau-oamenii-mai-bine-in-trecut-4073753">Dormeau oamenii mai bine în trecut?</a></h2></article>
        </body></html>
        """
        let stub = RouteStub { url in url == "https://www.digi24.ro/autor/maria-isopescu" ? (200, Data(page.utf8)) : nil }
        let service = ArchiveSearchService(client: stub, perSourceTimeout: .seconds(2), health: SourceHealthTracker())
        let articles = await service.fetchPage(source: .digi24, query: "Maria Isopescu", page: 1, mode: .author)
        let found = try #require(articles)
        #expect(!found.isEmpty)
        #expect(found.allSatisfy { $0.author == "Maria Isopescu" })
    }
}

@Suite("Hydration of archive rows")
struct HydrationTests {
    static let slugURL = URL(string: "https://www.digi24.ro/stiri/actualitate/guvernul-a-adoptat-bugetul-2600100")!

    static func placeholder(day: CalendarDay = CalendarDay(year: 2023, month: 12, day: 5)!) -> Article {
        DateArchiveProvider.articles(from: [SitemapEntry(url: slugURL, date: day.start.addingTimeInterval(8 * 3600))], day: day, source: .digi24)[0]
    }

    static let page = """
    <html><head><title>Guvernul a adoptat bugetul pe 2024 | Digi24</title>
    <meta property="og:title" content="Guvernul a adoptat bugetul pe 2024 - Digi24">
    <meta property="og:description" content="Executivul a aprobat proiectul de buget.">
    <meta property="og:image" content="https://s.iw.ro/buget.jpg">
    <meta property="article:published_time" content="2023-12-05T08:42:00+02:00">
    </head><body><div class="author-meta">Editor : <a href="/autor/maria-isopescu">M.I.</a></div></body></html>
    """

    @Test("A slug placeholder gets the real headline, exact time, summary, image and byline")
    func applyMetadata() {
        let article = Self.placeholder()
        #expect(article.isPlaceholderTitle)
        let metadata = PageMetadataParser.parse(html: Self.page, url: article.url)
        let hydrated = ArticleHydrator.apply(metadata, to: article)
        #expect(hydrated.title == "Guvernul a adoptat bugetul pe 2024")
        #expect(!hydrated.isPlaceholderTitle)
        #expect(hydrated.summary == "Executivul a aprobat proiectul de buget.")
        #expect(hydrated.imageURL?.absoluteString == "https://s.iw.ro/buget.jpg")
        #expect(hydrated.author == "Maria Isopescu")
        #expect(CalendarDay.calendar.component(.minute, from: hydrated.publishedAt) == 42)
    }

    @Test("A page's later 'updated' stamp never moves an article to another day")
    func keepsDay() {
        let article = Self.placeholder()
        var metadata = PageMetadataParser.parse(html: Self.page, url: article.url)
        metadata.publishedAt = Date(timeIntervalSince1970: 1_797_152_400)
        #expect(ArticleHydrator.apply(metadata, to: article).publishedAt == article.publishedAt)
    }

    @Test("Hydration reads at most 4 pages at once and each URL only once")
    func bounded() async {
        let stub = RouteStub { _ in
            try? await Task.sleep(for: .milliseconds(30))
            return (200, Data(Self.page.utf8))
        }
        let hydrator = ArticleHydrator(client: stub, maxConcurrent: 4, perArticleTimeout: .seconds(2))
        let rows = (0..<12).map { index in
            Article(id: "id\(index)", source: .digi24, title: "Guvernul a adoptat bugetul \(index)", summary: "",
                    url: URL(string: "https://www.digi24.ro/stiri/a-\(2600100 + index)")!, imageURL: nil, publishedAt: .now,
                    category: .actualitate, rawCategory: nil, isNoise: false)
        }
        let log = HydratedLog()
        await hydrator.hydrate(rows) { article in await log.add(article) }
        #expect(await log.count == 12)
        #expect(stub.peak <= 4)
        await hydrator.hydrate(rows) { article in await log.add(article) }
        #expect(stub.requestCount == 12)
    }

    @Test("Merging keeps a real headline over a slug one, a journalist over a desk")
    func merging() {
        let slug = Self.placeholder()
        let real = Article(id: slug.id, source: .digi24, title: "Guvernul a adoptat bugetul pe 2024", summary: "Rezumat", url: slug.url,
                           imageURL: nil, publishedAt: slug.publishedAt, category: .actualitate, rawCategory: nil, isNoise: false,
                           author: "Redacția Digi24")
        let merged = SearchMatcher.merge(local: [slug.withAuthor("Maria Isopescu")], remote: [real])
        #expect(merged.count == 1)
        #expect(merged[0].title == "Guvernul a adoptat bugetul pe 2024")
        #expect(merged[0].author == "Maria Isopescu")
    }
}

actor HydratedLog {
    var items: [Article] = []
    var count: Int { items.count }
    func add(_ article: Article) { items.append(article) }
}

@Suite("Sănătate and Educație categories")
struct HealthEducationCategoryTests {
    static func classify(_ title: String, url: String = "https://www.digi24.ro/stiri/actualitate/x-1", source: NewsSource = .digi24,
                         raw: String? = nil) -> NewsCategory {
        CategoryClassifier.classify(source: source, rawCategory: raw, url: URL(string: url)!, title: title)
    }

    @Test("URL sections and RSS categories")
    func explicit() {
        #expect(Self.classify("Orice", url: "https://observatornews.ro/sanatate/fara-carne-oua-si-lapte-485380.html", source: .observator) == .sanatate)
        #expect(Self.classify("Orice", url: "https://www.digi24.ro/stiri/actualitate/educatie/calendar-2600130") == .educatie)
        #expect(Self.classify("Orice", url: "https://agerpres.ro/educatie-stiinta/2026/12/09/x--1", source: .agerpres) == .educatie)
        #expect(Self.classify("Orice", raw: "Sănătate") == .sanatate)
        #expect(Self.classify("Orice", raw: "Sanatate") == .sanatate)
        #expect(Self.classify("Orice", raw: "Învățământ") == .educatie)
        #expect(Self.classify("Orice", raw: "Educatie") == .educatie)
        #expect(Self.classify("Orice", raw: "Medical") == .sanatate)
    }

    @Test("Romanian headlines, with and without diacritics", arguments: [
        ("Ministerul Sănătății anunță o campanie de vaccinare", NewsCategory.sanatate),
        ("Ministerul Sanatatii anunta o campanie de vaccinare", .sanatate),
        ("Epidemie de gripă declarată în București", .sanatate),
        ("Medicii din spitalul județean protestează", .sanatate),
        ("CNAS schimbă lista de medicamente compensate", .sanatate),
        ("Calendarul Bacalaureat 2025 a fost publicat", .educatie),
        ("Rezultatele la BAC 2024: rata de promovare", .educatie),
        ("Evaluarea Națională 2025: subiectele la matematică", .educatie),
        ("Ministerul Educației schimbă structura anului școlar", .educatie),
        ("Elevii și profesorii din școli intră în vacanță", .educatie),
        ("Titularizare 2025: câte posturi sunt", .educatie),
    ])
    func headlines(title: String, expected: NewsCategory) {
        #expect(Self.classify(title) == expected)
    }

    @Test("No false reclassification", arguments: [
        "Accident grav pe A1, un rănit transportat la spital",
        "Operațiune a poliției la Constanța",
        "Bac-ul de pe Dunăre a fost oprit din cauza ceții",
        "Universitatea Craiova a câștigat derby-ul",
        "Guvernul a aprobat bugetul pe 2024",
    ])
    func noFalsePositives(title: String) {
        #expect(![.sanatate, .educatie].contains(Self.classify(title)))
    }

    @Test("Politics, economy, world and sport sections are never reclassified by keywords")
    func explicitSectionsWin() {
        #expect(Self.classify("Ministrul Educației a demisionat", url: "https://www.digi24.ro/stiri/actualitate/politica/x-1") == .politica)
        #expect(Self.classify("Vaccinul anti-COVID în SUA", url: "https://www.digi24.ro/stiri/externe/x-1") == .extern)
        #expect(Self.classify("Medicii sportivi și spitalul clubului", url: "https://www.digi24.ro/stiri/sport/x-1") == .sport)
    }

    @Test("Sidebar, symbols and tolerant decoding")
    func model() throws {
        #expect(NewsCategory.sidebarCategories.suffix(2) == [.sanatate, .educatie])
        #expect(NewsCategory.sanatate.displayName == "Sănătate")
        #expect(NewsCategory.educatie.displayName == "Educație")
        #expect(NewsCategory.sanatate.symbolName == "cross.case")
        #expect(NewsCategory.educatie.symbolName == "graduationcap")
        let decoded = try JSONDecoder().decode([NewsCategory].self, from: Data(#"["actualitate","sanatate","viitoare"]"#.utf8))
        #expect(decoded == [.actualitate, .sanatate, .divers])
    }

    @Test("Briefing separates health and education stories; a minister's resignation stays politics")
    func briefing() {
        func make(_ title: String, _ category: NewsCategory) -> Article {
            Article(id: title, source: .digi24, title: title, summary: "", url: URL(string: "https://www.digi24.ro/stiri/x-1")!,
                    imageURL: nil, publishedAt: .now, category: category, rawCategory: nil, isNoise: false)
        }
        #expect(BriefingDomain.classify(make("Campanie de vaccinare în școli", .sanatate)) == .sanatate)
        #expect(BriefingDomain.classify(make("Calendarul Bacalaureat 2025", .educatie)) == .educatie)
        #expect(BriefingDomain.classify(make("Ministrul Sănătății și-a dat demisia", .sanatate)) == .politica)
        #expect(BriefingDomain.sanatate.title == "Sănătate")
    }

    @Test("Observator: a journalist's page is known before any of their stories was seen")
    func observatorAuthors() async throws {
        #expect(ObservatorAuthors.pages(of: "Lucia Cujbă").map(\.absoluteString) == ["https://observatornews.ro/autori/lucia-cujba-id175.html"])
        #expect(ObservatorAuthors.pages(of: "Iancu Iulia").map(\.lastPathComponent) == ["iulia-iancu-id133.html"])
        #expect(ObservatorAuthors.pages(of: "Cineva Necunoscut").isEmpty && ObservatorAuthors.pages(of: "").isEmpty)

        let page = """
        <html><body><h1>Lucia Cujbă</h1><ul><li><a href="https://observatornews.ro/politic/primele-masuri-in-romania-dupa-refuzul-austriei-500100.html">\
        Primele măsuri în România, după refuzul Austriei</a><p>pe 13.12.2022 la 10:39</p></li></ul></body></html>
        """
        let site = RouteStub { $0.hasPrefix("https://observatornews.ro/autori/lucia-cujba-id175.html") ? (200, Data(page.utf8)) : nil }
        let query = SearchQuery(text: "Lucia Cujbă", mode: .author, sources: [.observator])
        let step = await ArchiveSearchService(client: site, health: SourceHealthTracker()).step(source: .observator, query: query, cursor: ArchiveCursor(), now: .now)
        #expect(step.articles?.map(\.title) == ["Primele măsuri în România, după refuzul Austriei"])
        #expect(step.articles?.first?.author == "Lucia Cujbă")
    }
}
