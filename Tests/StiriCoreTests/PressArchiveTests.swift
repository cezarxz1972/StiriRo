import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization
import Testing
@testable import StiriCore

@Suite("Press archive 2008-2017")
struct PressArchiveTests {
    static func post(_ title: String, _ body: String, date: String = "2010-05-04T12:00:00", gmt: String? = nil, link: String = "http://www.mediafax.ro/a-1", author: String = "Ana Pop") -> [String: Any] {
        ["link": link, "title": ["rendered": title], "content": ["rendered": "<p>\(body)</p>"], "excerpt": ["rendered": ""],
         "date": date, "date_gmt": gmt ?? date, "_embedded": ["author": [["name": author]]]]
    }

    static func json(_ posts: [[String: Any]]) -> Data { try! JSONSerialization.data(withJSONObject: posts) }
    static let mediafax = PressArchiveOutlet.all[0], hotnews = PressArchiveOutlet.all[1]

    @Test("Phrases stay whole, words may go on, numbers may not")
    func matching() {
        let law = PressArchiveQuery("„Legea 1/2011” educației")
        #expect(law.from.year == 2008 && law.to.year == 2017, "a year after a slash is no date")
        #expect(law.matches(folded: PressArchiveQuery.fold("Legea 1/2011 a educației naționale")))
        #expect(!law.matches(folded: PressArchiveQuery.fold("Legea 11/2011 a educației")))
        let order = PressArchiveQuery("OUG 34/2009")
        #expect(order.matches(folded: "textul oug 34 2009 privind"))
        #expect(!order.matches(folded: "oug 34 din anul 2009"))
        #expect(PressArchiveQuery("alegeri").matches(folded: "dupa alegerile de ieri"))
        #expect(!PressArchiveQuery("UE").matches(folded: "uefa"))
        #expect(PressArchiveQuery("  \"\" ").isEmpty)
    }

    @Test("Years in the text choose the days", arguments: [
        ("criza 2009-2012", "criza", "2009-01-01", "2012-12-31"), ("criza între 2009 și 2012", "criza", "2009-01-01", "2012-12-31"),
        ("buget din 2010 până în 2011", "buget", "2010-01-01", "2011-12-31"), ("buget în 2010", "buget", "2010-01-01", "2010-12-31"),
        ("buget 2012..2009", "buget", "2009-01-01", "2012-12-31"), ("vot 2014-11-02 - 2014-11-16", "vot", "2014-11-02", "2014-11-16"),
        ("2010", "2010", "2008-01-01", "2017-12-31"), ("buget 2023", "buget 2023", "2008-01-01", "2017-12-31"),
        ("\"buget 2010\" vot", "\"buget 2010\" vot", "2008-01-01", "2017-12-31"),
    ])
    func years(typed: String, text: String, from: String, to: String) {
        let query = PressArchiveQuery(typed)
        #expect([query.text, query.from.iso, query.to.iso] == [text, from, to])
    }

    @Test("The passage shown is where the words are")
    func snippet() {
        let body = String(repeating: "text lung fără legătură ", count: 40) + "apoi impozitul forfetar a fost introdus " + String(repeating: "și altele ", count: 40)
        let snippet = PressArchiveQuery("forfetar").snippet(of: body)
        #expect(snippet.contains("impozitul forfetar") && snippet.hasPrefix("…") && snippet.hasSuffix("…") && snippet.count <= 242)
    }

    @Test("The question sent to an outlet")
    func address() {
        let query = PressArchiveQuery("\"criza\" buget 2010")
        let address = PressArchiveService.url(Self.mediafax, query: query, page: 2)!.absoluteString
        #expect(address.hasPrefix("https://www.mediafax.ro/wp-json/wp/v2/posts?search=criza%20buget&after=2010-01-01T00:00:00&before=2010-12-31T23:59:59&per_page=50&page=2"))
        #expect(PressArchiveService.url(Self.hotnews, query: query, page: 1)!.absoluteString.contains("search=%22criza%22%20buget&"))
    }

    @Test("Stories without the words or outside the days are left out")
    func parsing() async throws {
        let service = PressArchiveService { _ in
            Self.json([Self.post("Criza economică", "Bugetul &amp; criza.", gmt: "2010-05-04T09:00:00"), Self.post("Sport", "Fotbal", link: "https://www.mediafax.ro/b-2"),
                       Self.post("Criza", "buget", date: "2018-01-02T10:00:00", link: "https://www.mediafax.ro/c-3")])
        }
        let page = try await service.page(1, of: Self.mediafax, for: PressArchiveQuery("criza buget"))
        let story = try #require(page.stories.first)
        #expect(page.stories.count == 1 && !page.hasMore)
        #expect(story.article.url.absoluteString == "https://www.mediafax.ro/a-1")
        #expect(story.article.author == "Ana Pop" && story.article.summary == "Bugetul & criza.")
        #expect(story.article.publishedAt == RomanianDateParser.date(from: "2010-05-04T09:00:00Z"))
    }

    @MainActor
    private func settled(_ model: PressArchiveModel) async throws {
        for _ in 0..<1000 where model.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!model.isWorking)
    }

    @Test("Outlets answer on their own; the ones that failed can be asked again")
    @MainActor
    func model() async throws {
        let asked = Mutex<[String]>([])
        let refuses = Mutex(true)
        let model = PressArchiveModel(service: PressArchiveService { url in
            asked.withLock { $0.append(url.host()!) }
            switch url.host()! {
            case "www.mediafax.ro": return Self.json((0..<50).map { Self.post("Criza \($0)", "buget", link: "https://www.mediafax.ro/\(url.query()!.contains("page=2&") ? "p" : "q")\($0)") })
            case "hotnews.ro" where refuses.withLock({ $0 }): throw HTTPClient.HTTPError.status(429)
            default: return Self.json([])
            }
        }, debounce: .milliseconds(20))
        #expect(!model.isOn)
        model.turnOn(typed: "")
        #expect(asked.withLock { $0.isEmpty }, "nothing is asked before something is typed")
        model.update(text: "cri")
        model.update(text: "criza 2009")
        try await settled(model)
        #expect(asked.withLock { Set($0) } == ["www.mediafax.ro", "hotnews.ro", "www.prosport.ro"])
        #expect(asked.withLock { $0.count } == 3)
        #expect(model.status["gandul"] == .startsLater(2011) && model.status["hotnews"] == .refused)
        #expect(model.listed.isEmpty, "the stories are of 2010")
        model.setYears(2008...2010)
        #expect(asked.withLock { $0.count } == 3, "the year in the text wins")
        model.update(text: "criza")
        try await settled(model)
        #expect(model.listed.count == 50 && model.status["mediafax"] == .found(50))
        #expect(model.hasMore && !model.isRetry)
        refuses.withLock { $0 = false }
        model.more()
        try await settled(model)
        #expect(model.listed.count == 100 && model.status["hotnews"] == .found(0))
        model.scope = .author
        #expect(model.listed.isEmpty)
        model.scope = .title
        #expect(model.listed.count == 100)
    }

    @Test("Typing back to the same search asks nothing")
    @MainActor
    func sameSearch() async throws {
        let count = Mutex(0)
        let model = PressArchiveModel(service: PressArchiveService { _ in
            count.withLock { $0 += 1 }
            return Self.json([])
        }, debounce: .milliseconds(200))
        model.turnOn(typed: "criza")
        try await settled(model)
        let first = count.withLock { $0 }
        model.update(text: "crizab")
        model.update(text: "criza ")
        #expect(!model.isWorking)
        model.submit()
        #expect(count.withLock { $0 } == first)
        model.turnOff()
        #expect(!model.isOn)
    }

    // MARK: The Turso index

    static let key = PressArchiveKey(address: " libsql://arhiva-ana.turso.io/ ", token: "cheie\n")!

    static func answer(_ rows: [[String]]) -> Data {
        let cols = ["url", "source_id", "source_name", "title", "snippet", "author", "published_at"].map { ["name": $0] }
        let cells = rows.map { $0.map { ["type": "text", "value": $0] } }
        return try! JSONSerialization.data(withJSONObject: ["results": [
            ["type": "ok", "response": ["type": "execute", "result": ["cols": cols, "rows": cells]]], ["type": "ok", "response": ["type": "close"]],
        ]])
    }

    static let row = ["http://www.zf.ro/criza-1", "zf", "Ziarul Financiar", "Criza", "Bugetul", "", "2010-05-04T12:00:00Z"]

    @Test("Only a secure address and a whole key are taken")
    func keys() {
        #expect(Self.key.address.absoluteString == "https://arhiva-ana.turso.io" && Self.key.token == "cheie")
        #expect(PressArchiveKey(address: "http://a.turso.io", token: "x") == nil)
        #expect(PressArchiveKey(address: "arhiva", token: "x") == nil)
        #expect(PressArchiveKey(address: "libsql://a.turso.io", token: "x y") == nil)
    }

    @Test("The key file is readable only by its owner")
    func keyFile() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "cheie-\(UUID().uuidString)/k.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let file = PressArchiveKeyFile(url: url)
        #expect(file.load() == nil)
        try file.save(Self.key)
        try file.save(Self.key)
        #expect(file.load() == Self.key)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        try file.remove()
        #expect(file.load() == nil)
    }

    @Test("The index is asked with the same rules, and its stories keep their outlet and day")
    func index() async throws {
        let asked = Mutex<URLRequest?>(nil)
        let index = PressArchiveIndex(key: Self.key) { request in
            asked.withLock { $0 = request }
            return (Self.answer([Self.row]), 200)
        }
        let page = try await index.page(2, for: PressArchiveQuery("OUG 34/2009 alegeri OR 2010"))
        let request = try #require(asked.withLock { $0 })
        #expect(request.url?.absoluteString == "https://arhiva-ana.turso.io/v2/pipeline")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer cheie")
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        let statement = try #require((body["requests"] as? [[String: Any]])?.first?["stmt"] as? [String: Any])
        #expect((statement["sql"] as? String)?.contains("LIMIT 51 OFFSET 50") == true)
        #expect((statement["args"] as? [[String: String]])?.map { $0["value"] } == ["\"34 2009\" \"oug\" \"alegeri\"* \"or\"", "2009-12-31T22:00:00Z", "2010-12-31T22:00:00Z"])
        #expect((statement["sql"] as? String)?.contains("year BETWEEN 2010 AND 2010") == true)
        let story = try #require(page.stories.first)
        #expect(!page.hasMore && story.outlet.name == "Ziarul Financiar" && story.article.author == nil)
        #expect(story.article.url.absoluteString == "https://www.zf.ro/criza-1" && story.article.datePrecision == .day)
    }

    @Test("A wrong key or another database is explained")
    func wrongKey() async {
        await #expect(throws: PressArchiveIndex.Failure.refusedKey) { try await PressArchiveIndex(key: Self.key) { _ in (Data(), 401) }.check() }
        let missing = Data(#"{"results":[{"type":"error","error":{"message":"SQLite error: no such table: articles_archive"}},{"type":"ok"}]}"#.utf8)
        await #expect(throws: PressArchiveIndex.Failure.noArchive) { try await PressArchiveIndex(key: Self.key) { _ in (missing, 200) }.check() }
    }

    @Test("Connected, the index is searched beside the six outlets")
    @MainActor
    func connected() async throws {
        let model = PressArchiveModel(service: PressArchiveService { _ in Self.json([Self.post("Criza", "buget")]) }, debounce: .zero)
        model.turnOn(typed: "criza")
        try await settled(model)
        #expect(model.total == 1 && !model.hasIndex && model.status["index"] == nil)
        await #expect(throws: PressArchiveIndex.Failure.refusedKey) { try await model.connect(PressArchiveIndex(key: Self.key) { _ in (Data(), 403) }) }
        #expect(!model.hasIndex)
        try await model.connect(PressArchiveIndex(key: Self.key) { _ in (Self.answer([Self.row]), 200) })
        try await settled(model)
        #expect(model.total == 2 && model.status["index"] == .found(1))
        #expect(model.outlets.map(\.outlet.name).contains("Ziarul Financiar"))
        try model.disconnect()
        try await settled(model)
        #expect(model.total == 1 && model.status["index"] == nil)
    }

    // MARK: Reading

    struct Site: HTTPFetching {
        let answer: @Sendable () throws -> Data
        func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
            .data(try answer(), HTTPValidators(etag: nil, lastModified: nil))
        }
    }

    static let story = Article(id: "a", source: .external(domain: "mediafax.ro"), title: "Criza economică ajunge în România", summary: "", url: URL(string: "https://www.mediafax.ro/a-1")!,
                               imageURL: nil, publishedAt: RomanianDateParser.date(from: "2010-05-04T09:00:00Z")!, category: .divers, rawCategory: nil, isNoise: false)

    static func page(_ title: String, paragraphs: Int = 5) -> Data {
        let text = String(repeating: "Un paragraf destul de lung despre criza economică din România și despre bugetul țării. ", count: 3)
        return Data("<html><head><meta property=\"og:title\" content=\"\(title)\"></head><body><article>\(String(repeating: "<p>\(text)</p>", count: paragraphs))</article></body></html>".utf8)
    }

    final class Asked: Sendable { let urls = Mutex<[String]>([]) }

    @Test("A page that is gone, refused or replaced is read from the Wayback copy of its day", arguments: 0..<3)
    func savedCopy(kind: Int) async throws {
        let asked = Asked()
        let service = ArticleContentService(externalClient: Site {
            switch kind {
            case 0: throw HTTPClient.HTTPError.status(404)
            case 1: throw HTTPClient.HTTPError.browserCheck
            default: return Self.page("Ultimele știri de astăzi")
            }
        }, wayback: WaybackService { request in
            let url = request.url!.absoluteString
            asked.urls.withLock { $0.append(url) }
            if url.contains("/wayback/available") {
                return (Data(#"{"archived_snapshots":{"closest":{"available":true,"status":"200","timestamp":"20100505120000","url":"http://web.archive.org/web/20100505120000/http://www.mediafax.ro/a-1"}}}"#.utf8), 200)
            }
            return (Self.page("Criza economică ajunge în România"), 200)
        }, store: nil)
        let page = try await service.openPressArchive(Self.story)
        #expect(asked.urls.withLock { $0.first }?.hasSuffix("&timestamp=20100504") == true)
        #expect(page.content.archivedCopyURL?.absoluteString == "https://web.archive.org/web/20100505120000id_/http://www.mediafax.ro/a-1")
        #expect(page.article.publishedAt == Self.story.publishedAt && page.article.title == Self.story.title)
    }

    @Test("A page that is there is read from the site, without asking the Wayback Machine")
    func live() async throws {
        let asked = Asked()
        let service = ArticleContentService(externalClient: Site { Self.page("Criza economică ajunge în România") }, wayback: WaybackService { request in
            asked.urls.withLock { $0.append(request.url!.absoluteString) }
            throw URLError(.badURL)
        }, store: nil)
        let page = try await service.openPressArchive(Self.story)
        #expect(page.content.archivedCopyURL == nil && asked.urls.withLock { $0.isEmpty })
    }

    @Test("Without a copy the site's own refusal is shown")
    func nowhere() async {
        let service = ArticleContentService(externalClient: Site { throw HTTPClient.HTTPError.status(404) },
                                            wayback: WaybackService { _ in (Data(#"{"archived_snapshots":{}}"#.utf8), 200) }, store: nil)
        await #expect(throws: HTTPClient.HTTPError.self) { try await service.openPressArchive(Self.story) }
    }

    @Test("Exports hold every story listed")
    func export() async throws {
        let query = PressArchiveQuery("criza buget")
        let stories = try await PressArchiveService { _ in Self.json([Self.post("Criza", "buget")]) }.page(1, of: Self.mediafax, for: query).stories
        let file = try #require(try JSONSerialization.jsonObject(with: PressArchiveExport.json(stories, query: query)) as? [String: Any])
        #expect(file["count"] as? Int == 1)
        #expect(PressArchiveExport.text(stories) == "2010-05-04 | Mediafax | Criza | https://www.mediafax.ro/a-1")
        #expect(PressArchiveExport.name(query) == "stiri-arhiva-2008-2017-criza-buget")
    }
}
