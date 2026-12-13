import Foundation
import Testing
@testable import StiriCore

@Suite("Compact FTS5 search index")
struct SearchIndexTests {
    private func makeURL() -> URL {
        URL.temporaryDirectory.appending(path: "stiri-index-\(UUID().uuidString)/db.sqlite")
    }

    private func article(_ title: String, _ source: NewsSource = .digi24, summary: String = "", author: String? = nil,
                         daysAgo: Double = 0, slug: String? = nil) -> Article {
        let slug = slug ?? (RomanianText.normalize(title).split(separator: " ").joined(separator: "-") + "-\(abs(title.hashValue % 100000))")
        let url = URL(string: "https://\(source.rawValue).test/\(slug)")!
        return Article(id: url.absoluteString, source: source, title: title, summary: summary, url: url, imageURL: nil,
                       publishedAt: Date.now.addingTimeInterval(-daysAgo * 86400), category: .actualitate, rawCategory: nil,
                       isNoise: false, author: author)
    }

    @Test("Fresh databases use FTS5, WAL and incremental auto-vacuum")
    func pragmas() async throws {
        let store = try ArticleStore(fileURL: makeURL())
        #expect(await store.userVersion() == ArticleStore.schemaVersion)
        #expect(await store.autoVacuumMode() == 2)
        await store.indexMetadata([article("Test")])
        #expect(await store.indexStats().articleCount == 1)
    }

    @Test("Migration from v2 keeps saved, history, reads, revisions, alerts and folds the archive into the index")
    func migrationFromV2() async throws {
        let url = makeURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let saved = article("Ședința de guvern salvată", .hotnews, summary: "Rezumat", author: "Ana Pop", daysAgo: 400)
        let archived = article("Alegeri prezidențiale 2014", .agerpres, daysAgo: 4000)
        let read = article("Știre citită ieri", .protv, daysAgo: 1)
        let encoder = JSONEncoder()
        do {
            let legacy = try SQLiteDatabase(path: url.path(percentEncoded: false))
            for table in ["saved", "history", "extracted"] {
                try legacy.execute("CREATE TABLE \(table) (id TEXT PRIMARY KEY, date REAL NOT NULL, json BLOB NOT NULL)")
            }
            try legacy.execute("CREATE TABLE articles (id TEXT PRIMARY KEY, source TEXT NOT NULL, published REAL NOT NULL, json BLOB NOT NULL)")
            try legacy.execute("CREATE TABLE meta (key TEXT PRIMARY KEY, value BLOB NOT NULL)")
            try legacy.execute("CREATE TABLE authors (id TEXT PRIMARY KEY, author TEXT NOT NULL)")
            try legacy.execute("CREATE TABLE archive (id TEXT PRIMARY KEY, published REAL NOT NULL, seen REAL NOT NULL, json BLOB NOT NULL)")
            try legacy.execute("CREATE TABLE reads (id TEXT PRIMARY KEY, read REAL NOT NULL)")
            try legacy.execute("CREATE TABLE sent_alerts (id TEXT PRIMARY KEY, sent REAL NOT NULL)")
            try legacy.execute("""
                CREATE TABLE revisions (id TEXT PRIMARY KEY, published REAL NOT NULL, title TEXT NOT NULL, summary TEXT NOT NULL,
                    title_keys TEXT NOT NULL, summary_keys TEXT NOT NULL, previous_title TEXT, previous_summary TEXT, updated REAL)
                """)
            let now = Date.now.timeIntervalSince1970
            try legacy.execute("INSERT INTO saved VALUES (?, ?, ?)", [.text(saved.id), .double(now), .blob(encoder.encode(saved))])
            try legacy.execute("INSERT INTO history VALUES (?, ?, ?)", [.text(read.id), .double(now), .blob(encoder.encode(read))])
            try legacy.execute("INSERT INTO reads VALUES (?, ?)", [.text(read.id), .double(now)])
            try legacy.execute("INSERT INTO archive VALUES (?, ?, ?, ?)", [.text(archived.id), .double(archived.publishedAt.timeIntervalSince1970), .double(now), .blob(encoder.encode(archived))])
            let body = ExtractedArticle(title: saved.title, blocks: [.paragraph("Corpul articolului menționează rectificarea bugetară.")], method: .sourceRules)
            try legacy.execute("INSERT INTO extracted VALUES (?, ?, ?)", [.text(saved.id), .double(now), .blob(encoder.encode(body))])
            try legacy.execute("""
                INSERT INTO revisions VALUES (?, ?, 'Titlu nou', '', 'titlu nou', '', 'Titlu vechi', NULL, ?)
                """, [.text(read.id), .double(now), .double(now)])
            var alerts = AlertSettings()
            alerts.isEnabled = true
            try legacy.execute("INSERT INTO meta VALUES ('alertSettings', ?)", [.blob(encoder.encode(alerts))])
            try legacy.execute("PRAGMA user_version = 2")
        }
        let store = try ArticleStore(fileURL: url)
        #expect(await store.userVersion() == ArticleStore.schemaVersion)
        #expect(await store.autoVacuumMode() == 2)
        #expect(await store.savedEntries().map(\.id) == [saved.id])
        #expect(await store.historyEntries().map(\.id) == [read.id])
        #expect(await store.readIDs() == [read.id])
        #expect(await store.alertSettings().isEnabled)
        #expect(await store.applyingRevisions([read]).first?.previousTitle == "Titlu vechi")
        // Old archive hits, saved and history are all searchable; the body came along too.
        #expect(await store.searchLocal(SearchQuery(text: "prezidentiale")).map(\.id) == [archived.id])
        #expect(await store.searchLocal(SearchQuery(text: "sedinta")).map(\.id) == [saved.id])
        #expect(await store.searchLocal(SearchQuery(text: "rectificarea")).map(\.id) == [saved.id])
        #expect(await store.article(id: archived.id)?.title == archived.title)
        // Re-opening is a no-op.
        let again = try ArticleStore(fileURL: url)
        #expect(await again.indexStats().articleCount == 3)
    }

    @Test("FTS5 prefix, mid-word substring and multi-word AND over title, summary, author and body")
    func searchColumns() async throws {
        let store = try ArticleStore(fileURL: makeURL())
        let a = article("Guvernul aprobă bugetul pe 2027", summary: "Ședința a durat patru ore", author: "Ion Popescu")
        let b = article("Meci decisiv la Cluj", .protv, summary: "Echipa a câștigat", author: "Maria Ionescu")
        let c = article("Analiză economică", .hotnews, summary: "Despre inflație")
        await store.indexMetadata([a, b, c])
        let body = ExtractedArticle(title: c.title, blocks: [.paragraph("Banca Națională a decis o dobândă de referință nouă.")], method: .sourceRules)
        await store.indexBody(body, for: c)

        #expect(await store.searchLocal(SearchQuery(text: "guv")).map(\.id) == [a.id])          // prefix
        #expect(await store.searchLocal(SearchQuery(text: "ernul")).map(\.id) == [a.id])        // mid-word
        #expect(await store.searchLocal(SearchQuery(text: "sedinta")).map(\.id) == [a.id])      // summary, folded
        #expect(await store.searchLocal(SearchQuery(text: "popescu")).map(\.id) == [a.id])      // author
        #expect(await store.searchLocal(SearchQuery(text: "dobanda referinta")).map(\.id) == [c.id]) // body, AND
        #expect(await store.searchLocal(SearchQuery(text: "guvernul cluj")).isEmpty)            // AND across words
        #expect(await store.searchLocal(SearchQuery(text: "2027")).map(\.id) == [a.id])
        #expect(await store.searchLocal(SearchQuery(text: "ionescu", mode: .author)).map(\.id) == [b.id])
        #expect(await store.searchLocal(SearchQuery(text: "ionescu", mode: .title)).isEmpty)
        #expect(await store.searchLocal(SearchQuery(text: "a", sources: [.protv])).map(\.id) == [b.id])
        // Two letters match many rows, paged with LIMIT/OFFSET.
        let all = await store.searchLocal(SearchQuery(text: "e", sort: .newest), limit: 2)
        let rest = await store.searchLocal(SearchQuery(text: "e", sort: .newest), limit: 2, offset: 2)
        #expect(all.count == 2 && rest.count == 1)
        #expect(Set((all + rest).map(\.id)) == [a.id, b.id, c.id])
    }

    @Test("Body-only matches carry a highlighted context snippet; headline hits rank first")
    func snippetsAndRanking() async throws {
        let store = try ArticleStore(fileURL: makeURL())
        let headline = article("Inflația scade în decembrie", daysAgo: 30)
        let bodyOnly = article("Analiză despre economie", .hotnews, daysAgo: 1)
        await store.indexMetadata([headline, bodyOnly])
        await store.indexBody(ExtractedArticle(title: bodyOnly.title, blocks: [.paragraph("Specialiștii spun că inflația va continua.")], method: .sourceRules), for: bodyOnly)
        let hits = await store.searchIndex(SearchQuery(text: "inflatia"))
        #expect(hits.map(\.article.id) == [headline.id, bodyOnly.id])
        #expect(hits[0].bodySnippet == nil)
        let snippet = try #require(hits[1].bodySnippet)
        #expect(String(snippet.text[snippet.highlight]) == "inflația")
        #expect(await store.countIndex(SearchQuery(text: "inflatia")) == [.digi24: 1, .hotnews: 1])
    }

    @Test("Remote hits are upserted as metadata and enrich, never duplicate")
    func remoteUpsert() async throws {
        let store = try ArticleStore(fileURL: makeURL())
        let hit = article("Arhivă 2019: reforma pensiilor", .observator, daysAgo: 2500)
        await store.storeArchive([hit])
        await store.storeArchive([hit.withAuthor("Andrei Ene")])
        #expect(await store.indexStats().articleCount == 1)
        #expect(await store.searchLocal(SearchQuery(text: "ene", mode: .author)).map(\.id) == [hit.id])
        // A later copy without author keeps the known byline searchable.
        await store.storeArchive([hit])
        #expect(await store.searchLocal(SearchQuery(text: "ene", mode: .author)).count == 1)
    }

    @Test("Unsaved bodies roll off after 7 days or beyond 150; saved bodies stay")
    func bodyRetention() async throws {
        let store = try ArticleStore(fileURL: makeURL())
        let saved = article("Salvat cu corp")
        let old = article("Deschis acum 10 zile")
        let body = ExtractedArticle(title: "x", blocks: [.paragraph("Conținut lung al articolului.")], method: .sourceRules)
        await store.save(saved)
        let past = Date.now.addingTimeInterval(-10 * 86400)
        await store.indexBody(body, for: saved, now: past)
        await store.indexBody(body, for: old, now: past)
        var recent: [Article] = []
        for index in 0..<160 {
            let item = article("Articol recent \(index)", slug: "recent-\(index)")
            recent.append(item)
            await store.indexBody(body, for: item, now: Date.now.addingTimeInterval(Double(index)))
        }
        await store.pruneBodies()
        #expect(await store.hasIndexedBody(id: saved.id))
        #expect(!(await store.hasIndexedBody(id: old.id)))
        #expect(await store.isIndexed(id: old.id))  // metadata row stays searchable
        #expect(await store.indexStats().bodyCount == ArticleStore.unsavedBodyLimit + 1)
        #expect(await store.hasIndexedBody(id: recent.last!.id))
        #expect(!(await store.hasIndexedBody(id: recent.first!.id)))
    }

    @Test("Storage cap prunes unsaved bodies then old rows, truncates the WAL and keeps saved stories")
    func storageCap() async throws {
        let url = makeURL()
        let store = try ArticleStore(fileURL: url)
        let saved = article("Articol salvat important", daysAgo: 900)
        await store.save(saved)
        let filler = String(repeating: "text de umplutură pentru index ", count: 40)
        var batch: [Article] = []
        for index in 0..<3000 {
            batch.append(article("Știre veche \(index) despre subiect", .digi24, summary: filler, daysAgo: 30 + Double(index % 500), slug: "veche-\(index)"))
        }
        await store.indexMetadata(batch)
        let body = ExtractedArticle(title: "x", blocks: [.paragraph(filler + filler)], method: .sourceRules)
        await store.indexBody(body, for: batch[0])
        let before = await store.usedBytes()
        let cap = before / 3
        let report = await store.enforceStorageCap(maxBytes: cap)
        #expect(report.rowsDeleted > 0)
        #expect(report.bodiesStripped == 1)
        #expect(await store.usedBytes() <= cap)
        #expect(await store.walBytes() == 0)
        #expect(await store.fileBytes() < before)
        #expect(await store.savedEntries().map(\.id) == [saved.id])
        #expect(await store.isIndexed(id: saved.id))
        #expect(await store.searchLocal(SearchQuery(text: "important")).map(\.id) == [saved.id])
        // The FTS index stays consistent with the catalog after deletes.
        let remaining = await store.indexStats().articleCount
        #expect(await store.searchLocal(SearchQuery(text: "veche"), limit: 5000).count == remaining - 1)
    }
}
