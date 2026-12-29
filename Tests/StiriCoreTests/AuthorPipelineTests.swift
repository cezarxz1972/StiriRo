import Foundation
import Testing
@testable import StiriCore

/// Test-only raw access to the store's database.
extension ArticleStore {
    func _execute(_ sql: String, _ values: [SQLiteDatabase.Value] = []) {
        try? db.execute(sql, values)
    }

    /// Canonical URLs whose FTS5 `author_norm` column matches (no LIKE fallback).
    func _ftsAuthorIDs(_ name: String) -> [String] {
        let match = "{author_norm} : (" + SearchMatcher.terms(name).map { "\"\($0)\"" }.joined(separator: " ") + ")"
        return (try? db.query(
            "SELECT c.id FROM articles_fts f JOIN catalog c ON c.rowid = f.rowid WHERE articles_fts MATCH ?", [.text(match)]
        ) { $0.text(0) })?.compactMap { $0 } ?? []
    }

    func _authorNorm(_ id: String) -> String? {
        (try? db.query("SELECT author_norm FROM catalog WHERE id = ?", [.text(id)]) { $0.text(0) })?.first ?? nil
    }
}

/// Byline write-back, the negative cache, the startup consistency pass and the search index.
@Suite("Author write-back, enrichment queue and search sync")
struct AuthorPipelineTests {
    static func makeStore() throws -> (ArticleStore, URL) {
        let url = TestFolder.root.appending(path: "stiri-authors-\(UUID().uuidString)/db.sqlite")
        return (try ArticleStore(fileURL: url), url)
    }

    /// A Știrile ProTV Sănătate article as its feed delivers it: no byline.
    static func proTV(_ index: Int, title: String? = nil, author: String? = nil) -> Article {
        let url = URL(string: "https://stirileprotv.ro/sanatate/articol-\(index)-\(4_000_000 + index).html")!
        return Article(id: url.absoluteString, source: .protv,
                       title: title ?? "Știre de sănătate numărul \(index) despre alimentație și prevenție",
                       summary: "", url: url, imageURL: nil, publishedAt: Date(timeIntervalSince1970: 1_797_152_400 - Double(index) * 600),
                       category: .sanatate, rawCategory: "Sănătate", isNoise: false, author: author)
    }

    static func page(author: String) -> Data {
        Data(#"<html><head><script type="application/ld+json">{"@type":"NewsArticle","author":[{"@type":"Person","name":"\#(author)"}]}</script></head><body><p>Text.</p></body></html>"#.utf8)
    }

    // MARK: Write-back

    @Test("Reader extraction write-back: articles, authors and articles_fts.author_norm update at once")
    func readerWriteBack() async throws {
        let (store, _) = try Self.makeStore()
        let article = Self.proTV(1, title: "Reguli simple pentru masa de sărbători. Ce cantități de mâncare nu ne afectează sănătatea")
        await store.upsert([article])
        #expect(await store._ftsAuthorIDs("Andreea Groza").isEmpty)

        await store.recordAuthor("Andreea Groza", for: article)

        #expect(await store.authorLookup(ids: [article.id])[article.id] == .some("Andreea Groza"))
        #expect(await store.authorCheckedAt(id: article.id) != nil)
        #expect(await store._ftsAuthorIDs("Andreea Groza") == [article.id])
        #expect(await store._ftsAuthorIDs("andreea groza") == [article.id])
        let hits = await store.searchLocal(SearchQuery(text: "Andreea Groza", mode: .author))
        #expect(hits.map(\.id) == [article.id])
        #expect(hits.first?.author == "Andreea Groza")
        // The feed cache returns the byline too (cards after a relaunch).
        #expect(await store.cachedArticles(now: article.publishedAt).first { $0.id == article.id }?.author == "Andreea Groza")
    }

    @Test("A byline for a URL the index has never seen creates its row, so it is searchable at once")
    func writeBackCreatesIndexRow() async throws {
        let (store, _) = try Self.makeStore()
        let article = Self.proTV(2)
        #expect(await store.isIndexed(id: article.id) == false)
        await store.recordAuthor("Andreea Groza", for: article)
        #expect(await store._ftsAuthorIDs("Groza") == [article.id])
    }

    @Test("A feed refresh never erases or downgrades an enriched byline in the index")
    func feedRefreshKeepsByline() async throws {
        let (store, _) = try Self.makeStore()
        // Enrichment ran before the feed row was first inserted (Latest item, race).
        let first = Self.proTV(3)
        await store.storeAuthor("Andreea Groza", for: first.id)
        await store.upsert([first])
        #expect(await store._ftsAuthorIDs("Andreea Groza") == [first.id])
        // The feed later carries only the desk byline: the journalist stays indexed.
        let desk = Self.proTV(3, author: "Stirileprotv.ro")
        await store.upsert([desk])
        #expect(await store._ftsAuthorIDs("Andreea Groza") == [first.id])
        #expect(await store.applyingAuthors([desk]).first?.author == "Andreea Groza")
        // "None found" later never erases it either.
        await store.recordAuthor(nil, for: desk)
        #expect(await store.authorLookup(ids: [desk.id])[desk.id] == .some("Andreea Groza"))
    }

    // MARK: Negative cache and queue

    @Test("Checked URLs are never re-queued; unchecked ones beyond the first 30 (Sănătate) are enriched")
    func negativeCacheAndFullSweep() async throws {
        let (store, url) = try Self.makeStore()
        let articles = (0..<45).map { Self.proTV($0) }
        // Inspected earlier with no byline (and one with a byline).
        await store.storeAuthors([AuthorResult(article: articles[0], author: nil), AuthorResult(article: articles[1], author: "Ana Pop")])
        let stub = RouteStub { url in
            try? await Task.sleep(for: .milliseconds(5))
            let index = Int(url.split(separator: "-")[1]) ?? 0
            return (200, Self.page(author: "Reporter Număr\(String(repeating: "a", count: index % 3 + 1)) Ionescu"))
        }
        let service = AuthorEnrichmentService(client: stub, store: store, maxConcurrent: 4, batchSize: 8, flushInterval: .milliseconds(50), gate: .roomy())
        #expect(await service.enqueue(articles, priority: .background) == 43)
        let pending = await service.pendingIDs
        #expect(!pending.contains(articles[0].id) && !pending.contains(articles[1].id))
        #expect(pending.contains(articles[40].id))

        let log = Log()
        await service.drain { batch in await log.add(batch) }
        let found = await log.all
        #expect(found.count == 43)
        #expect(found[articles[44].id] != nil)
        #expect(stub.peak <= 4)
        #expect(stub.requestCount == 43)
        #expect(!stub.requested.contains(articles[0].url.absoluteString))
        // Every result was persisted and indexed.
        #expect(await store.checkedAuthorIDs(among: articles.map(\.id)).count == 45)
        #expect(await store._ftsAuthorIDs("Ionescu").count == 43)

        // Same session and after a relaunch: nothing is fetched again.
        #expect(await service.enqueue(articles, priority: .visible) == 0)
        let reopened = try ArticleStore(fileURL: url)
        let relaunched = AuthorEnrichmentService(client: stub, store: reopened, gate: .roomy())
        #expect(await relaunched.enqueue(articles, priority: .background) == 0)
        #expect(stub.requestCount == 43)
    }

    @Test("Visible cards jump to the front of the queue; journalists already named are skipped")
    func visiblePriority() async throws {
        let (store, _) = try Self.makeStore()
        let articles = (0..<12).map { Self.proTV($0) }
        let service = AuthorEnrichmentService(client: RouteStub { _ in nil }, store: store, gate: .roomy())
        await service.enqueue(articles, priority: .background)
        await service.enqueue([articles[11], articles[9]], priority: .visible)
        #expect(Array(await service.pendingIDs.prefix(2)) == [articles[11].id, articles[9].id])
        #expect(await service.pendingIDs.count == 12)
        // Desk byline and initials still need a journalist; a named journalist does not.
        #expect(AuthorEnrichmentService.needsAuthor(Self.proTV(20, author: "Redacția Digi24")))
        #expect(AuthorEnrichmentService.needsAuthor(Self.proTV(21, author: "M.I.")))
        #expect(!AuthorEnrichmentService.needsAuthor(Self.proTV(22, author: "Andreea Groza")))
    }

    @Test("A network failure is not remembered as 'no byline'")
    func failuresRetryLater() async throws {
        let (store, _) = try Self.makeStore()
        let article = Self.proTV(5)
        let service = AuthorEnrichmentService(client: RouteStub { _ in nil }, store: store, gate: .roomy())
        await service.enqueue([article], priority: .visible)
        await service.drain { _ in }
        #expect(await store.authorCheckedAt(id: article.id) == nil)
    }

    // MARK: Startup consistency

    @Test("Startup pass backfills articles_fts from enriched authors and cached Reader extractions")
    func startupBackfill() async throws {
        let (store, url) = try Self.makeStore()
        let enriched = Self.proTV(6), extracted = Self.proTV(7)
        await store.upsert([enriched, extracted])
        // State left by an older version: bylines known, index rows empty.
        await store._execute("INSERT OR REPLACE INTO authors (id, author, checked) VALUES (?, 'Andreea Groza', 0)", [.text(enriched.id)])
        await store._execute("UPDATE catalog SET author_norm = ''")
        await store.storeExtracted(ExtractedArticle(title: "x", author: "Ion Popescu", blocks: [.paragraph("Text")], method: .sourceRules),
                                   id: extracted.id)
        #expect(await store._ftsAuthorIDs("Andreea Groza").isEmpty)
        #expect(await store._ftsAuthorIDs("Ion Popescu").isEmpty)

        let reopened = try ArticleStore(fileURL: url)
        #expect(await reopened._ftsAuthorIDs("Andreea Groza") == [enriched.id])
        #expect(await reopened._ftsAuthorIDs("Ion Popescu") == [extracted.id])
        #expect(await reopened.authorLookup(ids: [extracted.id])[extracted.id] == .some("Ion Popescu"))
        #expect(await reopened.searchLocal(SearchQuery(text: "Popescu", mode: .author)).first?.author == "Ion Popescu")
        // Idempotent.
        #expect(await reopened.syncAuthorIndex() == 0)
        #expect(await reopened.userVersion() == ArticleStore.schemaVersion)
    }

    @Test("The byline preference never lets a desk or initials replace a journalist")
    func preference() {
        #expect(ArticleStore.preferredByline(new: "Redacția Digi24", previous: "Maria Isopescu") == "Maria Isopescu")
        #expect(ArticleStore.preferredByline(new: "M.I.", previous: "Maria Isopescu") == "Maria Isopescu")
        #expect(ArticleStore.preferredByline(new: nil, previous: "Maria Isopescu") == "Maria Isopescu")
        #expect(ArticleStore.preferredByline(new: "Maria Isopescu", previous: "Redacția Digi24") == "Maria Isopescu")
        #expect(ArticleStore.preferredByline(new: nil, previous: nil) == nil)
    }
}

actor Log {
    private(set) var all: [String: String] = [:]
    func add(_ batch: [String: String]) { all.merge(batch) { a, _ in a } }
}

/// "Ediție pe dată": historical days rank like Astăzi, against the end of that day.
@Suite("Historical date edition")
struct DateEditionTests {
    static let day = CalendarDay(year: 2023, month: 2, day: 15)!
    static let now = Date(timeIntervalSince1970: 1_797_152_400)   // 13 Dec 2026

    static func article(_ title: String, _ source: NewsSource, hour: Int, minute: Int = 0, image: Bool = true) -> Article {
        let slug = RomanianText.normalize(title).split(separator: " ").joined(separator: "-")
        let url = URL(string: "https://\(source.rawValue).example.ro/\(slug)")!
        let published = day.start.addingTimeInterval(Double(hour * 3600 + minute * 60))
        return Article(id: url.absoluteString, source: source, title: title, summary: "", url: url,
                       imageURL: image ? URL(string: "https://img.example.ro/\(slug).jpg") : nil, publishedAt: published,
                       category: .actualitate, rawCategory: nil, isNoise: false)
    }

    static var articles: [Article] {
        [
            article("Explozii puternice la o fabrică de armament din Serbia. Mai multe persoane ar fi fost rănite", .digi24, hour: 10),
            article("Imagini apocaliptice de la fabrica de muniții din Serbia. Exploziile au zguduit zona", .protv, hour: 10, minute: 40),
            article("Momentul exploziilor devastatoare din Serbia. Mărturii din infern la fabrica de armament", .observator, hour: 11, minute: 15),
            article("Guvernul a aprobat noile pensii speciale pentru magistrați", .digi24, hour: 9),
            article("Simona Halep revine pe teren la turneul de la Dubai", .protv, hour: 12),
            article("Cod galben de ninsori în Moldova și Muntenia până joi seară", .hotnews, hour: 8),
            article("BNR a menținut dobânda de politică monetară la 7 la sută", .agerpres, hour: 14),
            article("Campionatul de fotbal reîncepe după pauza de iarnă cu derby", .kanald, hour: 18),
            // Another day: never part of this edition.
            Article(id: "https://hotnews.example.ro/ieri", source: .hotnews, title: "Știre din ziua precedentă", summary: "",
                    url: URL(string: "https://hotnews.example.ro/ieri")!, imageURL: nil, publishedAt: day.start.addingTimeInterval(-60),
                    category: .actualitate, rawCategory: nil, isNoise: false),
        ]
    }

    @Test("A past day clusters across outlets and ranks against the end of that day, not Date.now")
    func historicalRanking() {
        let stories = DateEdition.rank(Self.articles, on: Self.day, now: Self.now)
        #expect(stories.count == 6)
        #expect(!stories.contains { $0.lead.id.hasSuffix("/ieri") })
        let top = stories.first
        #expect(top?.sourceCount == 3)
        #expect(top?.lead.title.contains("Serbia") == true)
        // Recency is meaningful (the day ends at midnight Bucharest time), and ordered by it.
        #expect(stories.allSatisfy { $0.breakdown.recency > 0.05 })
        let evening = stories.first { $0.lead.source == .kanald }?.breakdown.recency ?? 0
        let morning = stories.first { $0.lead.source == .hotnews }?.breakdown.recency ?? 0
        #expect(evening > morning)
        // Ranked against today instead, every recency would decay to nothing.
        let naive = RankingEngine().rank(articles: DateEdition.articles(Self.articles, on: Self.day), homepageSlugs: [:], now: Self.now)
        #expect(naive.allSatisfy { $0.breakdown.recency < 0.000_001 })
        #expect(DateEdition.referenceDate(for: Self.day, now: Self.now) == Self.day.nextStart)
        #expect(DateEdition.referenceDate(for: CalendarDay(containing: Self.now), now: Self.now) == Self.now)
    }

    @Test("Date field: Romanian and numeric dates, relative words; future days refused")
    func parsing() {
        for text in ["15 februarie 2023", "15 feb 2023", "15 Feb. 2023", "15.02.2023", "2023-02-15", "15/02/2023"] {
            #expect(DateEdition.parseDay(text, now: Self.now) == Self.day, "\(text)")
        }
        #expect(DateEdition.parseDay("ieri", now: Self.now) == CalendarDay(containing: Self.now).adding(days: -1))
        #expect(DateEdition.parseDay("15 februarie 2030", now: Self.now) == nil)
        #expect(DateEdition.parseDay("februarie", now: Self.now) == nil)
        #expect(DateEdition.mastheadTitle(Self.day) == "Știri 15 Februarie 2023")
    }
}
