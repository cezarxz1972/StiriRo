import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization
import Testing
@testable import StiriCore

/// Cards found by their address alone ("Parintele calistrat a fost iertat de mitropolie…"): they are
/// told apart, never replace what is known, and get the real headline, author, summary, time and
/// picture of their page as soon as somebody looks at them.
private enum Stub {
    static let page = URL(string: "https://stirileprotv.ro/stiri/actualitate/parintele-calistrat-a-fost-iertat-de-mitropolie-chiar-in-ajunul-craciunului-explicatiile-arhiepiscopiei-iasilor.html")!
    static let slugTitle = "Parintele calistrat a fost iertat de mitropolie chiar in ajunul craciunului explicatiile arhiepiscopiei iasilor"
    static let headline = "Preotul Calistrat a fost iertat de Mitropolie chiar în Ajunul Crăciunului. Explicațiile Arhiepiscopiei Iaşilor"
    static let day = CalendarDay.literal(2022, 12, 29)

    /// What the month file of the site gives: an address and the time of its last edit.
    static func hit(_ url: URL = page, source: NewsSource = .protv) -> Article {
        SitemapMatcher.articles(from: [SitemapEntry(url: url, date: day.start.addingTimeInterval(20 * 3600))],
                                volume: SitemapVolume(urls: [URL(string: "https://stirileprotv.ro/sitemap/2022.12.xml")!], first: .literal(2022, 12, 1), last: .literal(2022, 12, 31)),
                                source: source)[0]
    }

    static func hit(_ number: Int, on host: String = "stirileprotv.ro", source: NewsSource = .protv) -> Article {
        ArticleListingParser.article(url: URL(string: "https://\(host)/stiri/actualitate/o-stire-despre-craciunul-din-orasul-\(number)-al-tarii.html")!, title: nil, summary: "",
                                     imageURL: nil, published: day.start.addingTimeInterval(Double(3600 + number)), author: nil, source: source, precision: .day)
    }

    static func read() throws -> Article {
        ArticleHydrator.result(html: try Fixture.string("protv_2022_from_sitemap.html"), for: hit(), relevance: nil).article
    }

    static func html(_ title: String) -> Data {
        Data("""
        <html><head><link rel="canonical" href="https://stirileprotv.ro/stiri/x/y.html"><meta property="og:title" content="\(title) - Știrile ProTV">
        <meta property="og:description" content="Rezumatul știrii."><meta property="og:image" content="https://stirileprotv.ro/img/2022/12/29/foto.jpg">
        <meta property="article:published_time" content="2022-12-29T08:30:00+02:00"></head><body><h1>\(title)</h1></body></html>
        """.utf8)
    }

    static func store() throws -> ArticleStore {
        try ArticleStore(fileURL: FileManager.default.temporaryDirectory.appending(path: "stubs-\(UUID().uuidString).sqlite"))
    }
}

@Suite("Cards made from an address alone")
struct SitemapStubDetectionTests {
    @Test("Whatever comes from a month file or a saved address without a headline says so")
    func flagged() async throws {
        #expect(Stub.hit().title == Stub.slugTitle)
        #expect(Stub.hit().isSlugStub == true)
        #expect(Stub.hit().isPlaceholderTitle)
        let titled = SitemapEntry(url: Stub.page, date: Stub.day.start, title: Stub.headline)
        #expect(DateArchiveProvider.articles(from: [titled], day: Stub.day, source: .protv).map(\.isPlaceholderTitle) == [false])
        #expect(DateArchiveProvider.articles(from: [SitemapEntry(url: Stub.page, date: Stub.day.start)], day: Stub.day, source: .protv).map(\.isSlugStub) == [true])
        // The local archive of headlines keeps addresses too.
        let titles = try TitleArchive(fileURL: FileManager.default.temporaryDirectory.appending(path: "titles-\(UUID().uuidString).sqlite"), client: RouteStub { _ in nil })
        await titles.add([.init(url: Stub.page, title: nil, published: Stub.day.start, precision: .day)], source: .protv)
        #expect(await titles.search(SearchQuery(text: "craciunului")).map(\.isSlugStub) == [true])
    }

    @Test("Rows cached before the flag are recognised by their look, real headlines are not")
    func cached() throws {
        func row(_ title: String, summary: String = "", image: URL? = nil, author: String? = nil, url: URL = Stub.page) throws -> Article {
            let article = Article(id: URLCanonicalizer.canonical(url), source: .protv, title: title, summary: summary, url: url, imageURL: image, publishedAt: Stub.day.start,
                                  category: .actualitate, rawCategory: nil, isNoise: false, author: author)
            let data = try JSONEncoder().encode(article)
            #expect(!String(decoding: data, as: UTF8.self).contains("isSlugStub"))
            return try JSONDecoder().decode(Article.self, from: data)
        }
        #expect(try row(Stub.slugTitle).isPlaceholderTitle)
        // Written by an older version, which cut the address elsewhere.
        let numbered = URL(string: "https://www.digi24.ro/stiri/actualitate/guvernul-aproba-bugetul-pe-2023-2189675")!
        #expect(try row("Guvernul aproba bugetul pe 2023 2189675", url: numbered).isPlaceholderTitle)
        #expect(try row("guvernul aproba bugetul pe 2023", url: numbered).isPlaceholderTitle)
        #expect(try !row(Stub.headline).isPlaceholderTitle)
        #expect(try !row("Guvernul aprobă bugetul pe 2023", url: numbered).isPlaceholderTitle)
        #expect(try !row("Guvernul aproba bugetul pe 2023, dupa o noapte de negocieri", url: numbered).isPlaceholderTitle)
        // A summary, a picture or an author says nothing about the headline.
        #expect(try row("guvernul aproba bugetul pe 2023", summary: "Rezumat.", image: URL(string: "https://s.iw.ro/x.jpg"), author: "Ion Popescu", url: numbered).isPlaceholderTitle)
    }

    @Test("A headline that reads just like its address is real once its page said so")
    func confirmed() {
        let url = URL(string: "https://stirileprotv.ro/stiri/politic/guvernul-a-aprobat-bugetul.html")!
        let read = ArticleHydrator.result(html: String(decoding: Stub.html("Guvernul a aprobat bugetul"), as: UTF8.self), for: Stub.hit(url), relevance: nil).article
        #expect(read.title == "Guvernul a aprobat bugetul")
        #expect(!read.isPlaceholderTitle)
        #expect(read.merged(with: Stub.hit(url)).isPlaceholderTitle == false)
        #expect(Stub.hit(url).merged(with: read).summary == "Rezumatul știrii.")
    }

    @Test("The real copy wins whichever way two copies of a story are put together")
    func merging() throws {
        let read = try Stub.read(), stub = Stub.hit()
        for merged in [read.merged(with: stub), stub.merged(with: read), stub.completed(from: read)] {
            #expect(merged.title == Stub.headline)
            #expect(merged.isSlugStub == false)
            #expect(merged.summary == read.summary)
            #expect(merged.imageURL == read.imageURL)
        }
        // The file's time of the last edit does not move a story whose page was read.
        var edited = stub
        edited.publishedAt = read.publishedAt.addingTimeInterval(5 * 3600)
        edited.datePrecision = .second
        var minute = read
        minute.datePrecision = .minute
        #expect(minute.merged(with: edited).publishedAt == read.publishedAt)
        #expect(edited.merged(with: minute).publishedAt == read.publishedAt)
    }

    @Test("What an address gives is readable when its page cannot be read", arguments: [
        ("https://stirileprotv.ro/stiri/a/intr-un-accident-s-a-rasturnat-o-masina.html", "Într-un accident s-a rasturnat o masina"),
        ("https://stirileprotv.ro/stiri/a/ce-i-a-spus-dintr-o-data-cand-l-au-vazut.html", "Ce i-a spus dintr-o data cand l-au vazut"),
        ("https://stirileprotv.ro/stiri/a/cum-arata-planul-s-de-rezerva.html", "Cum arata planul s de rezerva"),
    ])
    func readable(_ address: String, _ expected: String) throws {
        #expect(try Stub.hit(#require(URL(string: address))).readableTitle == expected)
    }
}

@Suite("Stubs and SQLite")
struct SitemapStubStoreTests {
    @Test("A stub never takes the place of what was read, whoever writes it")
    func neverOverwrites() async throws {
        let store = try Stub.store(), read = try Stub.read(), stub = Stub.hit()
        await store.storeHydrated([read], pageAuthors: [read.id: read.author])
        await store.storeArchive([stub])
        await store.storeDayArchive([stub])
        await store.upsert([stub])
        await store.save(stub)
        await store.recordRead(stub)
        await store.storeExtracted(ExtractedArticle(title: "T", blocks: [.paragraph("Textul știrii, destul de lung.")], method: .sourceRules), for: stub)
        let kept = try #require(await store.searchIndex(SearchQuery(text: "Preotul Calistrat")).first?.article)
        #expect(kept.title == Stub.headline)
        #expect(kept.summary == read.summary)
        #expect(kept.imageURL == read.imageURL)
        #expect(kept.author == "Andreea Ghinea")
        #expect(kept.publishedAt == read.publishedAt)
        #expect(await store.savedEntries().map(\.article.title) == [Stub.headline])
        #expect(await store.historyEntries().map(\.article.title) == [Stub.headline])
    }

    @Test("A stored stub is healed by its page, everywhere it was kept")
    func heals() async throws {
        let store = try Stub.store(), read = try Stub.read()
        // As an older version left it: no flag.
        var old = Stub.hit()
        old.isSlugStub = nil
        await store.upsert([old])
        await store.recordRead(old)
        #expect(await store.searchIndex(SearchQuery(text: "calistrat")).map(\.article.isPlaceholderTitle) == [true])
        await store.storeHydrated([read], pageAuthors: [read.id: read.author])
        #expect(await store.searchIndex(SearchQuery(text: "arhiepiscopiei")).map(\.article.title) == [Stub.headline])
        #expect(await store.searchIndex(SearchQuery(text: "andreea ghinea", mode: .author)).count == 1)
        #expect(await store.cachedArticles(now: read.publishedAt.addingTimeInterval(3600)).map(\.title) == [Stub.headline])
        #expect(await store.historyEntries().map(\.article.title) == [Stub.headline])
        #expect(await store.storedDate(id: read.id)?.date == read.publishedAt)
    }

    @Test("What was read before is there before a card is shown, in one look")
    func enriching() async throws {
        let store = try Stub.store(), read = try Stub.read()
        await store.storeHydrated([read], pageAuthors: [read.id: read.author])
        let shown = await store.enriching([Stub.hit()] + (0..<500).map { Stub.hit($0) })
        #expect(shown.count == 501)
        #expect(shown[0].title == Stub.headline)
        #expect(shown[0].author == "Andreea Ghinea")
        #expect(shown[0].publishedAt == read.publishedAt)
        #expect(shown[0].isPlaceholderTitle == false)
        #expect(shown.dropFirst().allSatisfy { $0.isPlaceholderTitle })
    }

    @Test("Opening the story heals its row as well")
    func reader() async throws {
        let store = try Stub.store(), page = try Fixture.data("protv_2022_from_sitemap.html")
        let client = HTTPClient(gate: .roomy()) { request in
            (page, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/2", headerFields: nil)!)
        }
        _ = try await ArticleContentService(client: client, store: store).content(for: Stub.hit())
        let kept = try #require(await store.searchIndex(SearchQuery(text: "Preotul Calistrat")).first?.article)
        #expect(kept.title == Stub.headline)
        #expect(kept.author == "Andreea Ghinea")
    }
}

@Suite("The page behind a stub")
struct SitemapStubPageTests {
    @Test("Știrile ProTV: headline, author, summary, exact time and picture of the page")
    func proTV() throws {
        let read = try Stub.read()
        #expect(read.title == Stub.headline)
        #expect(!read.isPlaceholderTitle)
        #expect(read.author == "Andreea Ghinea")
        #expect(read.summary.hasPrefix("Preotul Calistrat Chifan, care a fost"))
        #expect(read.summary.contains("înainte de Crăciun"))
        #expect(read.publishedAt == ISO8601DateFormatter().date(from: "2022-12-29T12:41:00+02:00"))
        #expect(read.datePrecision != .day)
        #expect(read.imageURL?.path() == "/img/2022/11/10/220000/62302509.jpg")
        #expect(read.hasVideo == false)
        #expect(read.category == .actualitate)
    }

    @Test("The site's logo is never the picture")
    func logo() throws {
        let page = try Fixture.string("protv_2022_from_sitemap.html").replacing(/https:\/\/stirileprotv\.ro\/img\/2022[^"]*/, with: "https://stirileprotv.ro/build/stirileprotv26/static/Stirileprotv-og.png")
        #expect(ArticleHydrator.result(html: page, for: Stub.hit(), relevance: nil).article.imageURL == nil)
    }

    private static func title(_ head: String, body: String = "", url: URL = URL(string: "https://www.digi24.ro/stiri/guvernul-a-aprobat-bugetul-pe-2023-si-masurile-de-iarna-2189675")!) -> String? {
        PageMetadataParser.parse(html: "<html><head>\(head)</head><body>\(body)</body></html>", url: url).title
    }

    @Test("The headline of the story's own data, then of the page, then the one it shares")
    func order() {
        let shared = #"<meta property="og:title" content="Guvernul a aprobat bugetul &#238;n pripă | Digi24">"#
        let data = #"<script type="application/ld+json">{"@type":"NewsArticle","headline":"Guvernul a aprobat bugetul pe 2023 \u0219i m\u0103surile de iarn\u0103 &#8211; ce urmeaz\u0103"}</script>"#
        let heading = "<h1 class=\"t\">Guvernul a aprobat <b>bugetul</b> pe 2023</h1>"
        #expect(Self.title(shared + data, body: heading) == "Guvernul a aprobat bugetul pe 2023 și măsurile de iarnă – ce urmează")
        #expect(Self.title(shared, body: heading) == "Guvernul a aprobat bugetul pe 2023")
        #expect(Self.title(shared) == "Guvernul a aprobat bugetul în pripă")
        // A line break further on in the data does not lose the headline.
        #expect(Self.title(shared + data.replacing("\"}", with: "\",\"articleBody\":\"unu\ndoi\"}")) == "Guvernul a aprobat bugetul pe 2023 și măsurile de iarnă – ce urmează")
        // The name of the section in the <h1>, and the data of a list of other stories, are not it.
        #expect(Self.title(shared, body: "<h1>Actualitate</h1>") == "Guvernul a aprobat bugetul în pripă")
        #expect(Self.title(shared + #"<script type="application/ld+json">{"@type":"ItemList","headline":"Cele mai citite"}</script>"#) == "Guvernul a aprobat bugetul în pripă")
    }

    @Test("A headline cut short, or without its diacritics, is taken from where it is whole")
    func whole() {
        let long = "Guvernul a aprobat bugetul pe 2023 și măsurile de iarnă, după o noapte întreagă de negocieri între partidele coaliției"
        let cut = #"<script type="application/ld+json">{"@type":"NewsArticle","headline":"\#(long.prefix(96))"}</script>"#
        #expect(Self.title(cut, body: "<h1>\(long)</h1>") == long)
        let bare = #"<script type="application/ld+json">{"@type":"NewsArticle","headline":"Guvernul a aprobat bugetul si masurile de iarna"}</script>"#
        #expect(Self.title(bare, body: "<h1>Guvernul a aprobat bugetul și măsurile de iarnă</h1>") == "Guvernul a aprobat bugetul și măsurile de iarnă")
    }

    @Test("The outlet's name is not part of the headline", arguments: [
        "Titlul știrii - Știrile ProTV", "Titlul știrii | Stirileprotv.ro", "Titlul știrii - Știrile Pro TV", "Titlul știrii | Digi24", "Titlul știrii – Digi24.ro", "Titlul știrii | Observator News",
        "Titlul știrii - HotNews.ro", "Titlul știrii - AGERPRES", "Titlul știrii | Știrile Kanal D", "Titlul știrii",
    ])
    func suffix(_ title: String) { #expect(PageMetadataParser.cleanTitle(title) == "Titlul știrii") }

    @Test("What follows a dash and is no outlet stays")
    func dash() { #expect(PageMetadataParser.cleanTitle("Steaua - Dinamo 2 - 1") == "Steaua - Dinamo 2 - 1") }
}

@Suite("Reading one card")
struct SitemapStubCardTests {
    private static func hydrator(_ site: RouteStub, gate: SiteGate = .roomy(), copies: RouteStub? = nil) -> ArticleHydrator {
        ArticleHydrator(client: site, pacer: PacedFetcher(client: site, gate: gate), pacesEverySite: true, savedCopy: copies.map { copies in { @Sendable url in try await copies.data(from: url) } })
    }

    private static func article(_ reading: CardReading) -> Article? {
        if case .read(let result) = reading { result.article } else { nil }
    }

    @Test("Gone from the site: the copy the Wayback Machine saved, exactly as it was", arguments: [404, 410])
    func gone(_ status: Int) async throws {
        let page = try Fixture.data("protv_2022_from_sitemap.html")
        let site = RouteStub { _ in (status, Data()) }, copies = RouteStub { _ in (200, page) }
        let read = try #require(Self.article(await Self.hydrator(site, copies: copies).card(Stub.hit())))
        #expect(read.title == Stub.headline)
        #expect(site.requestCount == 1)
        #expect(copies.requested == ["https://web.archive.org/web/20221229180000id_/\(Stub.page.absoluteString)"])
        #expect(read.archivedCopyURL?.absoluteString == copies.requested.first)
    }

    @Test("The homepage in the place of a story is not the story")
    func homepage() async throws {
        let page = try Fixture.data("protv_2022_from_sitemap.html")
        let site = RouteStub { _ in (200, Data(#"<html><head><link rel="canonical" href="https://stirileprotv.ro/"><meta property="og:title" content="Știrile ProTV, cele mai noi știri"></head></html>"#.utf8)) }
        #expect(Self.article(await Self.hydrator(site, copies: RouteStub { _ in (200, page) }).card(Stub.hit()))?.title == Stub.headline)
        guard case .failed(isGone: true) = await Self.hydrator(site, copies: RouteStub { _ in (404, Data()) }).card(Stub.hit()) else { Issue.record("read"); return }
    }

    @Test("Nobody has it: said once, and an archive that does not answer is left alone until asked")
    func failed() async {
        let site = RouteStub { _ in (404, Data()) }, copies = RouteStub { _ in (503, Data()) }
        let hydrator = Self.hydrator(site, copies: copies)
        for number in 0..<3 {
            guard case .failed(isGone: true) = await hydrator.card(Stub.hit(number)) else { Issue.record("read"); return }
        }
        #expect(copies.requestCount == 1)
        _ = await hydrator.card(Stub.hit(0), isAsked: true)
        #expect(copies.requestCount == 2)
        // A page without any headline does not count as read.
        guard case .failed(isGone: false) = await Self.hydrator(RouteStub { _ in (200, Data("<html></html>".utf8)) }).card(Stub.hit()) else { Issue.record("read"); return }
    }

    @Test("A dropped connection is tried once more; a pause is passed on")
    func transient() async throws {
        let count = Mutex(0)
        let site = RouteStub { _ in count.withLock { $0 += 1; return $0 } == 1 ? (500, Data()) : (200, Stub.html("Un titlu adevărat")) }
        let digi = Stub.hit(1, on: "www.digi24.ro", source: .digi24)
        #expect(Self.article(await Self.hydrator(site).card(digi))?.title == "Un titlu adevărat")
        let gate = SiteGate.roomy()
        let until = await gate.recordRefusal(Stub.page)
        guard case .paused(until) = await Self.hydrator(site, gate: gate).card(Stub.hit()) else { Issue.record("asked"); return }
        #expect(site.requests(containing: "stirileprotv").isEmpty)
    }

    @Test("The same page is asked for once, however many cards want it")
    func once() async {
        let site = RouteStub { _ in try? await Task.sleep(for: .seconds(2)); return (200, Stub.html("Un titlu adevărat")) }
        let hydrator = Self.hydrator(site)
        await withTaskGroup(of: String?.self) { group in
            for _ in 0..<5 { group.addTask { Self.article(await hydrator.card(Stub.hit(1)))?.title } }
            for await title in group { #expect(title == "Un titlu adevărat") }
        }
        #expect(site.requestCount == 1)
    }

    @Test("No page left at the site: an old story is read from its saved copy, without a word about a copy; without one its card is told until when")
    func copyWhileWaiting() async throws {
        let page = try Fixture.data("protv_2022_from_sitemap.html")
        for isRefused in [false, true] {
            let gate = await ArchivePaceTests.gate(), site = RouteStub { _ in (200, page) }, copies = RouteStub { $0.contains("orasul-1-") ? (404, Data()) : (200, page) }
            if isRefused { await gate.recordRefusal(Stub.page) } else { for _ in 0..<14 { await gate.protv.pay() } }
            let hydrator = Self.hydrator(site, gate: gate, copies: copies)
            let read = try #require(Self.article(await hydrator.card(Stub.hit())))
            #expect(read.title == Stub.headline && read.author != nil && read.archivedCopyURL == nil)
            // Never saved: asked once, then left to the site.
            for _ in 0..<2 {
                guard case .paused(let until) = await hydrator.card(Stub.hit(1)) else { Issue.record("read"); return }
                #expect((5...95).contains(until.timeIntervalSinceNow))
            }
            #expect(site.requestCount == 0 && copies.requestCount == 2)
        }
    }

    @Test("A copy that names no author, and a recent story, are left to the site")
    func copyWithoutAuthor() async {
        let gate = await ArchivePaceTests.gate(), site = RouteStub { _ in (200, Data()) }, copies = RouteStub { _ in (200, Stub.html("Un titlu adevărat")) }
        for _ in 0..<14 { await gate.protv.pay() }
        let hydrator = Self.hydrator(site, gate: gate, copies: copies)
        guard case .paused = await hydrator.card(Stub.hit()) else { Issue.record("read"); return }
        #expect(copies.requestCount == 1)
        var recent = Stub.hit(2)
        recent.publishedAt = .now.addingTimeInterval(-86_400)
        guard case .paused = await hydrator.card(recent) else { Issue.record("read"); return }
        #expect(copies.requestCount == 1)
    }

    @Test("Cards on screen come before the rest of a search, and all pages are counted together")
    func onePace() async {
        let gate = await ArchivePaceTests.gate()
        // The month files a year's search reads at once leave room for the cards they bring.
        var months = 0
        while await gate.protv.wait(as: .months) == 0 { await gate.protv.pay(); months += 1 }
        #expect(months == 5)
        #expect(await gate.protv.wait(as: .months) <= ProTVRequestPacer.monthsApart)
        let site = RouteStub { _ in (200, Stub.html("Un titlu adevărat")) }, hydrator = Self.hydrator(site, gate: gate)
        var read = 0
        for number in 0..<12 where Self.article(await hydrator.card(Stub.hit(number))) != nil { read += 1 }
        #expect(read == 9)
        #expect(await gate.protv.balance() == 1)
        #expect(await gate.protv.wait(as: .search) > 0)
        #expect(await gate.protv.wait(as: .first) == 0)
    }

    @Test("A story of Știrile ProTV is asked for from the site itself")
    func referer() {
        #expect(HTTPClient.request(for: Stub.page).value(forHTTPHeaderField: "Referer") == "https://stirileprotv.ro/")
        #expect(HTTPClient.request(for: URL(string: "https://stirileprotv.ro/cautare/?q=x")!).value(forHTTPHeaderField: "Referer") == nil)
        #expect(HTTPClient.request(for: URL(string: "https://www.digi24.ro/stiri/x-1.html")!).value(forHTTPHeaderField: "Referer") == nil)
    }
}

@MainActor
@Suite("The queue behind the cards of a search")
struct SearchCardHydrationQueueTests {
    /// Pages that take a moment, and what was asked for.
    @MainActor private final class Pages {
        var asked: [String] = [], running: [String: Int] = [:], peak: [String: Int] = [:], cancelled = 0
        var answer: (Article, Bool) -> SearchCardHydrationQueue.Outcome = { _, _ in .done }
        var time: Duration = .milliseconds(30)

        func read(_ article: Article, _ isAsked: Bool) async -> SearchCardHydrationQueue.Outcome {
            let site = article.url.host() ?? ""
            asked.append(article.id)
            running[site, default: 0] += 1
            peak[site] = max(peak[site] ?? 0, running[site] ?? 0)
            defer { running[site, default: 0] -= 1 }
            do { try await Task.sleep(for: time) } catch {
                cancelled += 1
                return .cancelled
            }
            return answer(article, isAsked)
        }
    }

    private func queue(_ pages: Pages, spacing: ClosedRange<TimeInterval> = 0...0) -> SearchCardHydrationQueue {
        let queue = SearchCardHydrationQueue(spacing: spacing)
        queue.read = { article, isAsked in await pages.read(article, isAsked) }
        return queue
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<1000 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        return condition()
    }

    private func isIdle(_ queue: SearchCardHydrationQueue) -> Bool { queue.runningIDs.isEmpty && queue.waitingIDs.isEmpty }

    @Test("Of hundreds of cards only the first dozen are read, three of a site at a time, a little apart")
    func bounded() async throws {
        let pages = Pages(), queue = queue(pages, spacing: 0.03...0.05), cards = (0..<200).map { Stub.hit($0) }
        var left: [Date] = []
        queue.onChange = { if $1 == .loading { left.append(.now) } }
        queue.offer(Array(cards.prefix(SearchCardHydrationQueue.firstBatch)))
        queue.offer(Array(cards.prefix(SearchCardHydrationQueue.firstBatch)))
        #expect(queue.state(of: cards[0].id) == .loading)
        #expect(queue.state(of: cards[11].id) == .waiting)
        #expect(await eventually { isIdle(queue) })
        #expect(pages.asked == cards.prefix(12).map(\.id))
        #expect(try #require(pages.peak["stirileprotv.ro"]) <= 3)
        #expect(left.count == 12)
        for (one, next) in zip(left, left.dropFirst()) { #expect(next.timeIntervalSince(one) >= 0.028) }
        #expect(cards.prefix(12).allSatisfy { queue.state(of: $0.id) == nil && queue.takesCare(of: $0.id) })
        // Read once: seen again, they are left alone.
        cards.prefix(12).forEach(queue.appeared)
        #expect(isIdle(queue))
    }

    @Test("Two sites are read side by side, never more than six pages in all")
    func sites() async {
        let pages = Pages(), queue = queue(pages)
        pages.time = .milliseconds(100)
        queue.offer((0..<6).map { Stub.hit($0) } + (0..<6).map { Stub.hit($0, on: "www.digi24.ro", source: .digi24) } + (0..<3).map { Stub.hit($0, on: "observatornews.ro", source: .observator) })
        #expect(queue.runningIDs.count == 6)
        #expect(await eventually { isIdle(queue) })
        #expect(pages.asked.count == 15)
        #expect(pages.peak.values.allSatisfy { $0 <= 3 })
    }

    @Test("Cards on screen go first, those scrolled past give up their turn, and the first ones keep theirs")
    func scrolling() async {
        let pages = Pages(), queue = queue(pages), cards = (0..<40).map { Stub.hit($0) }
        queue.offer(Array(cards.prefix(5)))
        cards[5..<40].forEach(queue.appeared)
        cards.prefix(35).forEach { queue.disappeared($0.id) }
        #expect(queue.waitingIDs == (cards[35..<40] + cards[3..<5]).map(\.id))
        #expect(await eventually { isIdle(queue) })
        #expect(pages.asked == (cards[0..<3] + cards[35..<40] + cards[3..<5]).map(\.id))
        // Back on screen: now it is their turn.
        queue.appeared(cards[20])
        #expect(await eventually { pages.asked.last == cards[20].id && isIdle(queue) })
    }

    @Test("A new search stops everything of the one before")
    func generations() async {
        let pages = Pages(), queue = queue(pages)
        pages.time = .seconds(20)
        var told: [String: SearchCardHydrationQueue.State] = [:]
        queue.onChange = { told[$0] = $1 }
        queue.offer((0..<12).map { Stub.hit($0) })
        #expect(await eventually { pages.asked.count == 3 })
        #expect(told.count == 12)
        queue.begin()
        #expect(isIdle(queue))
        #expect(told.isEmpty)
        #expect(await eventually { pages.cancelled == 3 })
        pages.time = .milliseconds(5)
        queue.offer([Stub.hit(50)])
        #expect(await eventually { isIdle(queue) })
        #expect(pages.asked.count == 4)
        #expect(!queue.takesCare(of: Stub.hit(0).id))
    }

    @Test("Hidden, nothing runs; back again, the same pages go first after the card on screen")
    func pausing() async {
        let pages = Pages(), queue = queue(pages), cards = (0..<6).map { Stub.hit($0) }
        pages.time = .seconds(20)
        queue.offer(cards)
        #expect(await eventually { pages.asked.count == 3 })
        queue.pause()
        #expect(queue.runningIDs.isEmpty)
        #expect(await eventually { pages.cancelled == 3 })
        queue.appeared(Stub.hit(9))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(pages.asked.count == 3)
        pages.time = .milliseconds(5)
        queue.resume()
        #expect(await eventually { isIdle(queue) })
        #expect(Set(pages.asked[3..<7]) == Set((cards.prefix(3) + [Stub.hit(9)]).map(\.id)))
        #expect(pages.asked.count == 10)
    }

    @Test("A site that asks for a pause gets it, and the others go on")
    func resting() async {
        let pages = Pages(), queue = queue(pages), until = Date.now.addingTimeInterval(600)
        pages.answer = { article, _ in article.source == .protv ? .paused(until: until) : .done }
        let protv = (0..<5).map { Stub.hit($0) }, digi = (0..<4).map { Stub.hit($0, on: "www.digi24.ro", source: .digi24) }
        queue.offer(protv + digi)
        #expect(await eventually { queue.runningIDs.isEmpty })
        #expect(protv.allSatisfy { queue.state(of: $0.id) == .resting })
        #expect(digi.allSatisfy { queue.state(of: $0.id) == nil })
        #expect(pages.asked.count == 7)
    }

    @Test("When the pause is over its cards follow by themselves")
    func afterRest() async {
        let pages = Pages(), queue = queue(pages), until = Date.now.addingTimeInterval(0.3), cards = (0..<5).map { Stub.hit($0) }
        pages.answer = { _, _ in Date.now < until ? .paused(until: until) : .done }
        queue.offer(cards)
        #expect(await eventually { isIdle(queue) })
        #expect(Set(pages.asked) == Set(cards.map(\.id)))
        #expect(cards.allSatisfy { queue.state(of: $0.id) == nil })
    }

    @Test("A card that could not be read waits for the person, or for the connection")
    func retrying() async {
        let pages = Pages(), queue = queue(pages), cards = (0..<3).map { Stub.hit($0) }
        pages.answer = { article, isAsked in isAsked ? .done : .failed(isGone: article.id == cards[2].id) }
        cards.forEach(queue.appeared)
        #expect(await eventually { isIdle(queue) })
        #expect(queue.state(of: cards[0].id) == .failed(isGone: false))
        queue.offer(cards)
        #expect(isIdle(queue))
        queue.retry(cards[2])
        #expect(await eventually { queue.state(of: cards[2].id) == nil })
        pages.answer = { _, _ in .done }
        queue.disappeared(cards[1].id)
        queue.retryFailed(cards)
        #expect(await eventually { isIdle(queue) })
        #expect(pages.asked == [0, 1, 2, 2, 0].map { cards[$0].id })
    }

    @Test("A stub in the list becomes the real story, in the same place")
    func place() throws {
        let read = try Stub.read(), others = (0..<3).map { Stub.hit($0) }
        var stub = Stub.hit()
        stub.datePrecision = .day
        stub.publishedAt = others[1].publishedAt.addingTimeInterval(0.5)
        let query = SearchQuery(text: "craciunul", sort: .newest)
        let before = ArchiveResults.build(others + [stub], local: [], query: query).articles.map(\.id)
        #expect(before[1] == stub.id)
        let after = ArchiveResults.build(others + [read], local: [], query: query, places: [stub.id: stub.publishedAt]).articles
        #expect(after.map(\.id) == before)
        #expect(after[1].title == Stub.headline)
        // Sorted again on purpose, or on another day than thought: where its time puts it.
        #expect(ArchiveResults.build(others + [read], local: [], query: query).articles.first?.id == stub.id)
    }
}
