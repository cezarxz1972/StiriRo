import Foundation
import Testing
@testable import StiriCore

extension ArticleStore {
    /// Runs `work` while recording the query plan of every statement it executes.
    func recordingPlans(_ work: @Sendable (isolated ArticleStore) -> Void) -> [SQLiteDatabase.QueryPlan] {
        db.planLog = []
        defer { db.planLog = nil }
        work(self)
        return db.planLog ?? []
    }

    func indexedColumns() -> Set<String> {
        Set((try? db.query("""
            SELECT m.tbl_name || '.' || i.name FROM sqlite_master m, pragma_index_list(m.tbl_name) l, pragma_index_info(l.name) i
            WHERE m.type = 'table' AND i.seqno = 0
            """) { $0.text(0) }) ?? [])
    }
}

/// 20,000 realistic Romanian articles: speed, accuracy and query plans of the real store calls.
@Suite("SQLite at 20,000 articles", .serialized)
struct DatabaseBenchmarkTests {
    static let count = 20_000
    static let now = Fixture.captureDate
    static let outlets: [NewsSource] = NewsSource.builtIn + ["custom:g4media-ro", "custom:economedia-ro"].compactMap(NewsSource.init(rawValue:))
    static let authors = ["Ioana Andreescu", "Mihai Țurcanu", "Claudia Ariton", "Ștefan Pârvu", "Maria Dobrescu", "Andrei Ghiță", "Răzvan Mușat", "Oana Bălănescu"]
    static let subjects = ["Guvernul", "Parlamentul", "Banca Națională", "Primăria Capitalei", "Ministerul Sănătății", "Curtea Constituțională",
                           "Președintele României", "Poliția Rutieră", "Inspectoratul Școlar", "Comisia Europeană"]
    static let verbs = ["a aprobat", "a anunțat", "respinge", "pregătește", "a amânat", "dezbate", "contestă", "publică"]
    static let objects = ["bugetul pentru spitale", "creșterea pensiilor", "ordonanța privind energia", "calendarul examenelor", "autostrada Moldovei",
                          "noile tarife la electricitate", "reforma învățământului", "ajutorul pentru fermieri", "codul rutier", "planul anticorupție"]
    static let places = ["Cluj-Napoca", "Iași", "Timișoara", "Constanța", "Brașov", "Galați", "Târgu Mureș", "Bistrița", "Chișinău", "Oradea"]

    static func article(_ i: Int) -> Article {
        let source = outlets[i % outlets.count], place = places[(i / 7) % places.count]
        // One needle per 5,000 rows for the accuracy checks.
        let needle = i % 5_000 == 1_234 ? " la hidrocentrala Vidraru" : ""
        let title = "\(subjects[i % subjects.count]) \(verbs[(i / 3) % verbs.count]) \(objects[(i / 11) % objects.count]) din \(place)\(needle)"
        let url = URL(string: "https://\(source.rawValue.replacing("custom:", with: "").replacing("-ro", with: "")).ro/stiri/articol-\(i)") ?? URL(fileURLWithPath: "/")
        return Article(
            id: url.absoluteString, source: source, title: title,
            summary: "Decizia numărul \(i) a fost luată după consultări cu autoritățile din \(place), iar măsurile intră în vigoare de luna viitoare, potrivit unui comunicat.",
            url: url, imageURL: nil, publishedAt: now.addingTimeInterval(-Double(i) * 4_700), category: .actualitate, rawCategory: nil,
            isNoise: false, author: i % 3 == 0 ? nil : authors[i % authors.count])
    }

    static func body(_ i: Int) -> ExtractedArticle {
        ExtractedArticle(title: "t", blocks: (0..<12).map { .paragraph("Paragraful \($0) al articolului \(i) explică impactul asupra transportatorilor și al microîntreprinderilor din regiune.") }
                         + [.paragraph(i == 40 ? "Experții vorbesc despre seismograful portabil." : "Final.")], method: .sourceRules)
    }

    static func filledStore(at url: URL) async throws -> ArticleStore {
        let store = try ArticleStore(fileURL: url)
        let all = (0..<count).map(article)
        for start in stride(from: 0, to: count, by: 2_000) { await store.indexMetadata(Array(all[start..<start + 2_000])) }
        await store.upsert(Array(all[0..<600]))
        for i in 0..<120 { await store.storeExtracted(body(i), for: all[i]) }
        for i in stride(from: 0, to: 4_000, by: 20) { await store.save(all[i], at: now.addingTimeInterval(-Double(i))) }
        for i in 0..<300 { await store.recordRead(all[i * 3], at: now.addingTimeInterval(-Double(i))) }
        return store
    }

    /// Median of five runs after one warm-up.
    static func measure(_ work: () async -> Void) async -> Double {
        await work()
        var times: [Double] = []
        for _ in 0..<5 {
            let duration = await ContinuousClock().measure { await work() }
            times.append(Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15)
        }
        return times.sorted()[2]
    }

    @Test("Prefix, phrase, author, substring and date queries: correct, fast, and never a table scan", .timeLimit(.minutes(5)))
    func benchmark() async throws {
        let folder = TestFolder.root.appending(path: "newsro-bench-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try await Self.filledStore(at: folder.appending(path: "bench.sqlite"))
        let all = (0..<Self.count).map(Self.article)
        #expect(await store.indexStats().articleCount == Self.count)
        #expect(await store.isHealthy())
        #expect(await store.isSearchIndexConsistent())

        let queries: [(name: String, query: SearchQuery)] = [
            ("prefix “hidrocent”", SearchQuery(text: "hidrocent")),
            ("prefix “pens”, 1 in 10 rows", SearchQuery(text: "pens")),
            ("phrase “ordonanța privind energia”", SearchQuery(text: "ordonanța privind energia")),
            ("author “Mihai Țurcanu”", SearchQuery(text: "mihai turcanu", mode: .author)),
            ("substring “ntrala”", SearchQuery(text: "ntrala")),
            ("body text “seismograf”", SearchQuery(text: "seismograf")),
            ("newest first “iasi”", SearchQuery(text: "iasi", sort: .newest)),
            ("two letters “ul”", SearchQuery(text: "ul")),
        ]
        var report: [(String, Double)] = []
        for (name, query) in queries {
            report.append((name, await Self.measure { _ = await store.searchIndex(query, limit: 200) }))
            report.append(("count " + name, await Self.measure { _ = await store.countIndex(query) }))
        }
        let day = CalendarDay(containing: all[9_000].publishedAt)
        report.append(("one day", await Self.measure { _ = await store.articles(on: day) }))
        report.append(("saved list (200)", await Self.measure { _ = await store.savedEntries() }))
        report.append(("history list (300)", await Self.measure { _ = await store.historyEntries() }))
        report.append(("quick_check", await Self.measure { _ = await store.isHealthy() }))
        print("NewsRo FTS5 benchmark, \(Self.count) articles, \(await store.usedBytes() / 1_048_576) MB")
        for (name, ms) in report { print("  " + String(format: "%7.2f ms  ", ms) + name) }
        // Generous for a debug build on a busy Mac; a table scan per keystroke would be far slower.
        for (name, ms) in report { #expect(ms < 400, "\(name): \(ms) ms") }

        // Accuracy against a plain in-memory filter.
        func count(_ query: SearchQuery) async -> Int { await store.countIndex(query).values.reduce(0, +) }
        #expect(await Set(store.searchIndex(SearchQuery(text: "hidrocent")).map(\.article.id)) == Set(all.filter { $0.title.contains("hidrocentrala") }.map(\.id)))
        #expect(await Set(store.searchIndex(SearchQuery(text: "ntrala")).map(\.article.id)) == Set(all.filter { $0.title.contains("hidrocentrala") }.map(\.id)))
        #expect(await count(SearchQuery(text: "mihai turcanu", mode: .author)) == all.count { $0.author == "Mihai Țurcanu" })
        #expect(await count(SearchQuery(text: "ordonanta privind energia", mode: .title)) == all.count { $0.title.contains("ordonanța privind energia") })
        #expect(await store.searchIndex(SearchQuery(text: "ordonanța privind energia"), limit: 50).allSatisfy { $0.article.title.contains("ordonanța privind energia") })
        #expect(await store.searchIndex(SearchQuery(text: "seismograf")).map(\.article.id) == [all[40].id])
        #expect(await store.articles(on: day).map(\.id) == all.filter { day.contains($0.publishedAt) }.map(\.id))
        let newest = await store.searchIndex(SearchQuery(text: "iasi", sort: .newest), limit: 100).map(\.article.publishedAt)
        #expect(newest == newest.sorted(by: >) && newest.count == 100)

        // Plans of the statements those calls really run.
        let plans = await store.recordingPlans { store in
            for (_, query) in queries {
                _ = store.searchIndex(query, limit: 50)
                _ = store.countIndex(query)
            }
            _ = store.articles(on: day)
            _ = store.savedEntries()
            _ = store.historyEntries()
            _ = store.cachedArticles(now: Self.now)
            _ = store.customSourceArticleCounts()
            _ = store.indexStats()
            _ = store.article(id: all[5].id)
            _ = store.authorLookup(ids: [all[5].id])
            store.markRead(id: all[5].id)
            store.prune(now: Self.now)
        }
        #expect(plans.count > 30)
        for plan in plans {
            for step in plan.steps where step.hasPrefix("SCAN") {
                // Allowed: walking an index in order, FTS5's own structures, and the CTE results.
                let fine = step.contains("USING INDEX") || step.contains("USING COVERING INDEX") || step.contains("VIRTUAL TABLE")
                    || ["SCAN h", "SCAN fts", "SCAN hits"].contains(step)
                    // One row per feed, per deletion and per reporter: a few hundred at most, read once per cleanup.
                    || ["SCAN http_validators", "SCAN sync_state", "SCAN author_pages"].contains(step)
                #expect(fine, "\(step) in \(plan.sql)")
            }
        }
    }

    @Test("Every lookup column the app filters or sorts by has an index")
    func indexes() async throws {
        let folder = TestFolder.root.appending(path: "newsro-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "a.sqlite")
        let store = try ArticleStore(fileURL: url)
        let wanted: Set = ["catalog.id", "catalog.published", "catalog.outlet", "articles.id", "articles.published", "articles.source",
                           "saved.id", "saved.date", "history.date", "reads.id", "reads.read", "authors.id", "authors.checked",
                           "extracted.date", "revisions.published", "custom_sources.id"]
        #expect(await wanted.subtracting(store.indexedColumns()).isEmpty)
        // Opening again is a no-op: every step of the schema is idempotent.
        await store.save(Self.article(1))
        let reopened = try ArticleStore(fileURL: url)
        #expect(await reopened.userVersion() == ArticleStore.schemaVersion)
        #expect(await reopened.savedEntries().count == 1)
        #expect(await reopened.isHealthy())
    }

    @Test("Re-running every migration over a full database changes no row", arguments: 0...9)
    func migrationsAreIdempotent(from version: Int) async throws {
        let folder = TestFolder.root.appending(path: "newsro-migrate-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "a.sqlite")
        let store = try ArticleStore(fileURL: url)
        let items = (0..<40).map(Self.article)
        await store.upsert(items)
        await store.save(items[3])
        await store.recordRead(items[4])
        await store.storeAuthor("Ana Pop", for: items[0].id)
        await store.rewindSchema(to: version)
        let reopened = try ArticleStore(fileURL: url)
        #expect(await reopened.userVersion() == ArticleStore.schemaVersion)
        #expect(await reopened.indexStats().articleCount == 40)
        #expect(await reopened.savedEntries().map(\.id) == [items[3].id])
        #expect(await reopened.readIDs() == [items[4].id])
        #expect(await reopened.searchIndex(SearchQuery(text: "Ana Pop", mode: .author)).map(\.article.id) == [items[0].id])
        #expect(await reopened.isSearchIndexConsistent())
    }

    @Test("Databases opened by the Dec 20 build, and by the main line after it, gain what they lack", arguments: [7, 8, 9])
    func forkedSchema(version: Int) async throws {
        let folder = TestFolder.root.appending(path: "newsro-fork-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "a.sqlite")
        let store = try ArticleStore(fileURL: url)
        let item = Self.article(1)
        await store.upsert([item])
        await store.save(item)
        await store.recordRead(item)
        await store.trackRevisions([item])
        try await store.removeMainLineSchema(version: version)
        // The failure this repairs: the folder is not stored.
        await store.upsertSmartFolder(SmartFolder(id: "f", name: "Buget", query: "buget"))
        #expect(await store.smartFolders().isEmpty)

        let reopened = try ArticleStore(fileURL: url)
        #expect(await reopened.userVersion() == ArticleStore.schemaVersion)
        await reopened.upsertSmartFolder(SmartFolder(id: "f", name: "Buget", query: "buget"))
        #expect(await reopened.smartFolders().map(\.id) == ["f"])
        let edited = Article(id: item.id, source: item.source, title: "Parlamentul respinge complet proiectul de lege", summary: item.summary, url: item.url,
                             imageURL: nil, publishedAt: item.publishedAt, category: item.category, rawCategory: nil, isNoise: false)
        #expect(await reopened.trackRevisions([edited]).first?.previousTitle == item.title)
        #expect(await reopened.savedEntries().map(\.id) == [item.id])
        #expect(await reopened.historyEntries().map(\.id) == [item.id])
        #expect(await reopened.readIDs() == [item.id])
        #expect(await reopened.isHealthy())
        #expect(await reopened.isSearchIndexConsistent())
    }
}

extension ArticleStore {
    /// As if the app had been closed midway: the tables exist, the version says otherwise.
    func rewindSchema(to version: Int) { try? db.execute("PRAGMA user_version = \(version)") }

    /// The Dec 20 build numbered other steps 7 and 8, so neither of these was ever created.
    func removeMainLineSchema(version: Int) throws {
        try db.execute("DROP TABLE smart_folders")
        try db.execute("DROP INDEX revisions_body_updated")
        try db.execute("ALTER TABLE revisions DROP COLUMN previous_body_text")
        try db.execute("ALTER TABLE revisions DROP COLUMN body_updated_at")
        if version < 9 { try db.execute("DROP TABLE sync_state") }
        rewindSchema(to: version)
    }
}
