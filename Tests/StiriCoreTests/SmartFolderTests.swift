import Foundation
import Testing
@testable import StiriCore

@Suite("Dosare inteligente: SQLite CRUD, FTS5 evaluation, unread counts")
struct SmartFolderTests {
    static let now = Date(timeIntervalSince1970: 1_797_400_000)

    static func makeStore() throws -> (ArticleStore, URL) {
        let url = URL.temporaryDirectory.appending(path: "stiri-folders-\(UUID().uuidString)/db.sqlite")
        return (try ArticleStore(fileURL: url), url)
    }

    static func article(_ title: String, _ source: NewsSource = .digi24, summary: String = "", author: String? = nil,
                        category: NewsCategory = .actualitate, hoursAgo: Double = 1, slug: String? = nil) -> Article {
        let path = slug ?? "\(abs(title.hashValue))-\(source.rawValue)"
        let url = URL(string: "https://example.ro/stiri/\(path)")!
        return Article(id: url.absoluteString, source: source, title: title, summary: summary, url: url, imageURL: nil,
                       publishedAt: now.addingTimeInterval(-hoursAgo * 3600), category: category, rawCategory: nil,
                       isNoise: false, author: author)
    }

    static let corpus: [Article] = [
        article("Ministerul Sănătății anunță noi măsuri pentru spitale", .digi24, author: "Ion Popescu", category: .sanatate, slug: "a1"),
        article("Banca Națională a României menține dobânda de politică monetară", .hotnews, category: .economie, slug: "a2"),
        article("Iohannis, la Consiliul European de la Bruxelles", .protv, author: "Maria Ionescu", category: .politica, slug: "a3"),
        article("Ședința de guvern: bugetul pe 2027 a fost aprobat", .observator, author: "Ion Popescu", category: .politica, slug: "a4"),
        article("Meci spectaculos în Liga 1", .digi24, category: .sport, hoursAgo: 30, slug: "a5"),
        article("Guvernul discută din nou despre spitale regionale", .agerpres, summary: "Ministerul Sanatatii a prezentat planul.",
                category: .sanatate, hoursAgo: 24 * 10, slug: "a6"),
    ]

    static func seeded() async throws -> ArticleStore {
        let (store, _) = try makeStore()
        await store.indexMetadata(corpus, now: now)
        return store
    }

    // MARK: Parsing

    @Test("Query parsing: words, quoted phrases, OR / SAU, diacritics folded")
    func parsing() {
        let parsed = SmartFolderQuery.parse("„Ministerul Sănătății” OR spitale SAU \"Banca Națională\" dobândă")
        #expect(parsed.groups == [
            [.phrase(["ministerul", "sanatatii"])],
            [.term("spitale")],
            [.phrase(["banca", "nationala"]), .term("dobanda")],
        ])
        #expect(SmartFolderQuery.parse("  OR  ").isEmpty)
        #expect(SmartFolderQuery.parse("\"Iohannis\"").groups == [[.term("iohannis")]])
        // FTS5 syntax typed by the user is folded away: nothing can inject operators or columns.
        let expression = SmartFolderQuery.ftsExpression(SmartFolderQuery.parse("guvern* NEAR(x) {body_norm}: -a"))
        #expect(expression == "{title_norm summary_norm author_norm} : ((\"guvern\"* AND \"near\"* AND \"x\"* AND \"body\"* AND \"norm\"* AND \"a\"*))")
        #expect(SmartFolderQuery.ftsExpression(SmartFolderQuery.parse("")) == nil)
    }

    // MARK: CRUD

    @Test("CRUD: insert, read back, update, reorder, delete, survives reopening")
    func crud() async throws {
        let (store, url) = try Self.makeStore()
        #expect(await store.smartFolders().isEmpty)
        var first = SmartFolder(id: "f1", name: "Sănătate", icon: "cross.case", query: "\"Ministerul Sănătății\"",
                                sourceIDs: ["digi24", "hotnews"], categories: ["sanatate"], createdAt: Self.now, sortOrder: 0)
        await store.upsertSmartFolder(first)
        let second = SmartFolder(id: "f2", name: "Autor: Ion Popescu", icon: "person.text.rectangle", query: "",
                                 authorFilter: "  Ion Popescu ", createdAt: Self.now, sortOrder: await store.nextSmartFolderOrder())
        await store.upsertSmartFolder(second)
        var folders = await store.smartFolders()
        #expect(folders.map(\.id) == ["f1", "f2"])
        #expect(folders[0] == first)
        #expect(folders[1].authorFilter == "Ion Popescu")
        #expect(folders[1].sortOrder == 1)

        first.name = "Sănătate publică"
        first.categories = []
        await store.upsertSmartFolder(first)
        #expect(await store.smartFolder(id: "f1")?.name == "Sănătate publică")
        #expect(await store.smartFolder(id: "f1")?.categories == [])

        await store.reorderSmartFolders(["f2", "f1"])
        #expect(await store.smartFolders().map(\.id) == ["f2", "f1"])

        let reopened = try ArticleStore(fileURL: url)
        folders = await reopened.smartFolders()
        #expect(folders.map(\.id) == ["f2", "f1"])
        #expect(await reopened.userVersion() == ArticleStore.schemaVersion)
        #expect(ArticleStore.schemaVersion == 9)

        await reopened.deleteSmartFolder(id: "f2")
        #expect(await reopened.smartFolders().map(\.id) == ["f1"])
    }

    @Test("A folder with no filter at all is empty and matches nothing")
    func emptyFolder() async throws {
        let store = try await Self.seeded()
        let folder = SmartFolder(name: "Gol", query: "  ")
        #expect(folder.isEmpty)
        #expect(await store.smartFolderArticles(folder).isEmpty)
        #expect(await store.smartFolderUnreadCount(folder, now: Self.now) == 0)
    }

    // MARK: Evaluation

    @Test("FTS5: diacritic-insensitive prefix words, phrases and OR")
    func evaluation() async throws {
        let store = try await Self.seeded()
        func ids(_ query: String, sources: [String] = [], categories: [String] = [], author: String? = nil) async -> [String] {
            let folder = SmartFolder(name: "t", query: query, authorFilter: author, sourceIDs: sources, categories: categories)
            return await store.smartFolderArticles(folder).map { String($0.id.split(separator: "/").last!) }.sorted()
        }
        // Diacritics folded both ways, prefix match.
        #expect(await ids("sanatatii") == ["a1", "a6"])
        #expect(await ids("Sănăt") == ["a1", "a6"])
        // Exact phrase: words adjacent and in order.
        #expect(await ids("\"Ministerul Sănătății\"") == ["a1", "a6"])
        #expect(await ids("\"Sănătății Ministerul\"").isEmpty)
        // OR between alternatives, AND inside one.
        #expect(await ids("Iohannis OR dobânda") == ["a2", "a3"])
        #expect(await ids("spitale guvern") == ["a6"])
        #expect(await ids("spitale SAU bugetul") == ["a1", "a4", "a6"])
        // Source + topic filters.
        #expect(await ids("spitale", sources: ["digi24"]) == ["a1"])
        #expect(await ids("", categories: ["politica"]) == ["a3", "a4"])
        #expect(await ids("", sources: ["digi24"], categories: ["sport"]) == ["a5"])
        // Journalist filter alone, and combined with a topic.
        #expect(await ids("", author: "ion popescu") == ["a1", "a4"])
        #expect(await ids("bugetul", author: "Ion Popescu") == ["a4"])
        #expect(await ids("", categories: ["sanatate"], author: "Popescu") == ["a1"])
        // Newest first.
        let newest = await store.smartFolderArticles(SmartFolder(name: "t", query: "spitale"))
        #expect(newest.map(\.publishedAt) == newest.map(\.publishedAt).sorted(by: >))
        // Paging stays in SQLite.
        let folder = SmartFolder(name: "t", query: "spitale OR bugetul OR Iohannis")
        let page1 = await store.smartFolderArticles(folder, limit: 2, offset: 0)
        let page2 = await store.smartFolderArticles(folder, limit: 2, offset: 2)
        #expect(page1.count == 2 && page2.count == 2)
        #expect(Set(page1.map(\.id)).isDisjoint(with: page2.map(\.id)))
        #expect(await store.smartFolderCount(folder) == 4)
    }

    @Test("In-memory matcher agrees with the SQLite evaluator")
    func inMemoryAgreement() async throws {
        let store = try await Self.seeded()
        let folders = [
            SmartFolder(name: "1", query: "\"Ministerul Sănătății\" OR dobanda"),
            SmartFolder(name: "2", query: "spitale", sourceIDs: ["agerpres"]),
            SmartFolder(name: "3", query: "", authorFilter: "Popescu", categories: ["politica"]),
        ]
        for folder in folders {
            let sql = Set(await store.smartFolderArticles(folder, limit: 100).map(\.id))
            let memory = Set(Self.corpus.filter { SmartFolderQuery.matches($0, folder: folder) }.map(\.id))
            #expect(sql == memory, "\(folder.query)")
        }
    }

    @Test("A byline found later reaches the folder (author index sync)")
    func authorWriteBack() async throws {
        let store = try await Self.seeded()
        let folder = SmartFolder(name: "Maria", query: "", authorFilter: "Maria Ionescu")
        #expect(await store.smartFolderArticles(folder).count == 1)
        let later = Self.corpus[1]
        await store.storeAuthor("Maria Ionescu", for: later.id)
        #expect(await store.smartFolderArticles(folder).count == 2)
    }

    // MARK: Unread

    @Test("Unread badge: last 7 days only, drops when read, mark-all-read clears it")
    func unread() async throws {
        let store = try await Self.seeded()
        let folder = SmartFolder(id: "s", name: "Spitale", query: "spitale OR sanatatii")
        await store.upsertSmartFolder(folder)
        // a1 (1 h) matches; a6 is 10 days old: listed, but not counted.
        #expect(await store.smartFolderArticles(folder).count == 2)
        #expect(await store.smartFolderUnreadCount(folder, now: Self.now) == 1)
        await store.markRead(id: Self.corpus[0].id, at: Self.now)
        #expect(await store.smartFolderUnreadCount(folder, now: Self.now) == 0)
        await store.markUnread(id: Self.corpus[0].id)
        #expect(await store.smartFolderUnreadCounts(now: Self.now) == ["s": 1])

        // New matching articles after a refresh raise the badge (no polling: computed on demand).
        let fresh = [Self.article("Spitale noi în Iași", .hotnews, hoursAgo: 0.2, slug: "n1"),
                     Self.article("Ministerul Sănătății, control la spitale", .protv, hoursAgo: 0.1, slug: "n2")]
        await store.upsert(fresh)
        #expect(await store.smartFolderUnreadCount(folder, now: Self.now) == 3)

        let marked = await store.markSmartFolderRead(folder, now: Self.now)
        #expect(Set(marked.map { String($0.split(separator: "/").last!) }) == ["a1", "n1", "n2"])
        #expect(await store.smartFolderUnreadCount(folder, now: Self.now) == 0)
        let reads = await store.readIDs()
        #expect(reads.isSuperset(of: marked))
        // The old match outside the window was not touched.
        #expect(!reads.contains(Self.corpus[5].id))
        #expect(await store.markSmartFolderRead(folder, now: Self.now).isEmpty)
    }

    // MARK: Cleanup protection

    @Test("Cache maintenance, the storage cap and prune never touch smart folders")
    func survivesMaintenance() async throws {
        let (store, _) = try Self.makeStore()
        let folders = (0..<3).map { SmartFolder(id: "f\($0)", name: "Dosar \($0)", query: "spitale", createdAt: Self.now, sortOrder: $0) }
        for folder in folders { await store.upsertSmartFolder(folder) }
        var old: [Article] = []
        for index in 0..<400 {
            old.append(Self.article("Arhivă veche despre spitale numărul \(index) " + String(repeating: "text ", count: 40),
                                    .digi24, hoursAgo: 24 * 30 + Double(index), slug: "old-\(index)"))
        }
        await store.indexMetadata(old, now: Self.now)
        let service = CacheMaintenanceService(store: store)
        _ = await service.run(limit: .mb40, clearEverything: true, now: Self.now)
        await store.prune(now: Self.now)
        _ = await store.enforceStorageCap(maxBytes: 1, now: Self.now)
        #expect(await store.smartFolders() == folders)
    }
}
