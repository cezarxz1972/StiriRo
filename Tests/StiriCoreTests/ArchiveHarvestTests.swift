import Foundation
import Testing
@testable import StiriCore

/// Serves pages per URL and counts requests; unknown URLs are 404.
final class PagedStub: HTTPFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [String: (Int, Data)] = [:]
    private(set) var requested: [String] = []

    func set(_ url: String, status: Int = 200, _ body: String) {
        lock.withLock { bodies[url] = (status, Data(body.utf8)) }
    }

    var requestCount: Int { lock.withLock { requested.count } }

    func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
        let entry = lock.withLock { () -> (Int, Data)? in
            requested.append(url.absoluteString)
            return bodies[url.absoluteString]
        }
        guard let (status, data) = entry else { throw HTTPClient.HTTPError.status(404) }
        guard (200..<300).contains(status) else { throw HTTPClient.HTTPError.status(status) }
        return .data(data, HTTPValidators())
    }
}

@Suite("Multi-page archive harvesting")
struct ArchiveHarvestTests {
    /// A HotNews REST page of `count` posts, ids starting at `start`.
    static func hotnewsPage(_ start: Int, _ count: Int) -> String {
        "[" + (start..<(start + count)).map { index in
            """
            {"date":"2024-01-01T10:00:00","date_gmt":"2024-01-01T08:00:00","link":"https://hotnews.ro/buget-articol-\(index)",
             "title":{"rendered":"Buget articol \(index)"},"excerpt":{"rendered":""}}
            """
        }.joined(separator: ",") + "]"
    }

    static func hotnewsURL(_ query: String, page: Int) -> String {
        ArchiveSearchProvider.endpoints(for: .hotnews, query: query, page: page)[0].url.absoluteString
    }

    @Test("HotNews asks for 100 per page; page sizes and diacritic flags follow the audit")
    func providerFacts() {
        #expect(Self.hotnewsURL("buget", page: 2).contains("per_page=100"))
        #expect(ArchiveSearchProvider.fullPageThreshold(for: .hotnews) == 100)
        #expect(!ArchiveSearchProvider.mayBeDiacriticSensitive(.digi24))
        #expect(ArchiveSearchProvider.mayBeDiacriticSensitive(.protv))
        #expect(ArchiveSearchProvider.asciiVariant(of: "Ședința Guvernului") == "sedinta guvernului")
        #expect(ArchiveSearchProvider.asciiVariant(of: "buget 2027") == nil)
    }

    @Test("Ledger: dedup by canonical URL, short page or repeated page means complete, failure is retryable")
    func ledger() {
        var ledger = ArchiveHarvestLedger(sources: [.digi24])
        func items(_ range: Range<Int>) -> [Article] {
            range.map { Fixture.article("Titlu \($0)", source: .digi24, slug: "titlu-\($0)") }
        }
        #expect(ledger.record(.digi24, page: 1, articles: items(0..<10)).count == 10)
        #expect(ledger.status(.digi24).state == .hasMore)
        // An outlet that answers page 3 with page 2 again: nothing new → complete.
        #expect(ledger.record(.digi24, page: 2, articles: items(10..<20)).count == 10)
        #expect(ledger.record(.digi24, page: 3, articles: items(10..<20)).isEmpty)
        #expect(ledger.status(.digi24).state == .complete)
        #expect(ledger.status(.digi24).resultCount == 20)

        var failing = ArchiveHarvestLedger(sources: [.protv])
        _ = failing.record(.protv, page: 1, articles: items(0..<9))
        _ = failing.record(.protv, page: 2, articles: nil, failure: "HTTP 429")
        #expect(failing.status(.protv).state == .failed("HTTP 429"))
        #expect(failing.status(.protv).nextPage == 2)
        #expect(failing.status(.protv).canContinue)
        failing.resetFailure(.protv)
        #expect(failing.status(.protv).state == .idle)
        // A short page ends paging.
        _ = failing.record(.protv, page: 2, articles: items(9..<12))
        #expect(failing.status(.protv).state == .complete)
    }

    @Test("Standard search fetches up to 3 pages and stops early when an outlet runs out")
    func multiPage() async throws {
        let stub = PagedStub()
        stub.set(Self.hotnewsURL("buget", page: 1), Self.hotnewsPage(0, 100))
        stub.set(Self.hotnewsURL("buget", page: 2), Self.hotnewsPage(100, 40))
        stub.set(Self.hotnewsURL("buget", page: 3), Self.hotnewsPage(140, 100))
        let service = ArchiveSearchService(client: stub, perSourceTimeout: .seconds(5), health: SourceHealthTracker())
        let collected = Collector()
        let ledger = await service.harvest(SearchQuery(text: "buget"), sources: [.hotnews], maxPages: 3) { update in
            await collected.add(update)
        }
        #expect(ledger.status(.hotnews).state == .complete)
        #expect(ledger.status(.hotnews).pagesFetched == 2)
        #expect(ledger.status(.hotnews).resultCount == 140)
        #expect(!stub.requested.contains(Self.hotnewsURL("buget", page: 3)))
        #expect(await collected.articles.count == 140)
        #expect(Set(await collected.articles.map(\.id)).count == 140)
    }

    @Test("Deep scan continues from the next page; a failing outlet is reported and retried, never dropped")
    func deepScanAndRetry() async throws {
        let stub = PagedStub()
        for page in 1...4 { stub.set(Self.hotnewsURL("buget", page: page), Self.hotnewsPage((page - 1) * 100, 100)) }
        stub.set(Self.hotnewsURL("buget", page: 5), Self.hotnewsPage(400, 10))
        // Digi24 rate-limits (429) every route.
        let service = ArchiveSearchService(client: stub, perSourceTimeout: .seconds(5), health: SourceHealthTracker())
        let query = SearchQuery(text: "buget")
        var ledger = await service.harvest(query, sources: [.hotnews, .digi24], maxPages: 2) { _ in }
        #expect(ledger.status(.hotnews).state == .hasMore)
        #expect(ledger.status(.hotnews).nextPage == 3)
        guard case .failed = ledger.status(.digi24).state else {
            Issue.record("Digi24 should be marked failed")
            return
        }
        ledger = await service.harvest(query, sources: [.hotnews], ledger: ledger, maxPages: 15) { _ in }
        #expect(ledger.status(.hotnews).state == .complete)
        #expect(ledger.status(.hotnews).resultCount == 410)
        // Retry: Digi24 now answers.
        stub.set("https://www.digi24.ro/cautare?q=buget", """
            <div class="article"><a href="/stiri/economie/buget-2027-aprobat-4070001"><h2 class="article-title">Buget 2027 aprobat</h2></a>
            <span class="article-date">12.12.2026 10:00</span></div>
            """)
        ledger.resetFailure(.digi24)
        ledger = await service.harvest(query, sources: [.digi24], ledger: ledger, maxPages: 1) { _ in }
        #expect(ledger.status(.digi24).state != .failed("Sursa nu a răspuns (timp depășit sau limită de cereri)"))
        #expect(ledger.status(.hotnews).resultCount == 410)
    }

    @Test("Sparse answers to a query with diacritics are retried without them and merged by URL")
    func diacriticFallback() async throws {
        let stub = PagedStub()
        let withDiacritics = ArchiveSearchProvider.endpoints(for: .kanald, query: "ședința", page: 1)[0].url.absoluteString
        let ascii = ArchiveSearchProvider.endpoints(for: .kanald, query: "sedinta", page: 1)[0].url.absoluteString
        let card = { (slug: String, title: String) in
            "<article><a href=\"https://www.kanald.ro/\(slug)\"><h3>\(title)</h3></a><time datetime=\"2026-12-12T10:00:00+02:00\"></time></article>"
        }
        stub.set(withDiacritics, "<html><body>" + card("sedinta-de-guvern-de-vineri-a-durat-patru-ore-20552031", "Ședința de guvern de vineri a durat patru ore") + "</body></html>")
        stub.set(ascii, "<html><body>" + card("sedinta-de-guvern-de-vineri-a-durat-patru-ore-20552031", "Ședința de guvern de vineri a durat patru ore")
                 + card("sedinta-consiliului-local-din-bucuresti-amanata-20552032", "Sedinta consiliului local din Bucuresti amanata") + "</body></html>")
        let service = ArchiveSearchService(client: stub, perSourceTimeout: .seconds(5), health: SourceHealthTracker())
        let (articles, usedFallback) = await service.fetchPage(source: .kanald, query: "ședința", page: 1)
        let found = try #require(articles)
        #expect(stub.requested.contains(ascii))
        #expect(Set(found.map(\.id)).count == found.count)
        #expect(found.count == 2)
        #expect(usedFallback)
        // Digi24 is diacritic-insensitive (verified): never doubled.
        let before = stub.requestCount
        _ = await service.fetchPage(source: .digi24, query: "ședința", page: 1)
        #expect(stub.requestCount == before + 1)
    }
}

actor Collector {
    private(set) var articles: [Article] = []
    func add(_ update: ArchiveHarvestUpdate) { articles += update.articles }
}
