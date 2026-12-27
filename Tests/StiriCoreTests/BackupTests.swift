import Foundation
import Testing
@testable import StiriCore

@Suite("Backup and restore")
struct BackupTests {
    static let now = Date(timeIntervalSince1970: 1_797_776_000.25)

    static func temporaryStore() throws -> (ArticleStore, URL) {
        let folder = TestFolder.root.appending(path: "newsro-backup-\(UUID().uuidString)")
        return (try ArticleStore(fileURL: folder.appending(path: "a.sqlite")), folder)
    }

    static func url(_ text: String) -> URL { URL(string: text) ?? URL(fileURLWithPath: "/") }

    static func article(_ slug: String, source: NewsSource = .digi24, title: String, author: String? = "Ana Pop") -> Article {
        let page = url("https://www.example.ro/stiri/\(slug)")
        return Article(id: URLCanonicalizer.canonical(page), source: source, title: title, summary: "Rezumat \(slug).", url: page,
                       imageURL: url("https://img.example.ro/\(slug).jpg"), publishedAt: now.addingTimeInterval(-86_400.5), category: .politica,
                       rawCategory: "Politică", isNoise: false, author: author, datePrecision: .minute)
    }

    static let blocks: [ArticleBlock] = [
        .heading("Ce s-a decis"), .paragraph("Seismologii au prezentat harta actualizată."), .quote("Nu e nevoie de panică."), .listItem("Primul pas"),
        .image(url("https://img.example.ro/a.jpg"), caption: "Foto"), .table(headers: ["Oraș", "Grad"], rows: [["Iași", "VII"]]),
        .callout(title: "Date", lines: ["112"]), .embedCard(platform: .x, title: "INFP", excerpt: "Cutremur", url: url("https://x.com/infp/status/1")),
    ]

    /// A store with a saved article (full text), one saved without text, a custom source, rules and reads.
    static func filled(_ store: ArticleStore, custom: CustomSource) async throws {
        CustomSourceRegistry.shared.upsert(custom)
        await store.upsertCustomSource(custom)
        let full = article("harta", title: "Harta seismică a României")
        await store.storeExtracted(ExtractedArticle(title: full.title, author: "Ana Pop", blocks: blocks, method: .sourceRules), for: full)
        await store.save(full, at: now.addingTimeInterval(-3_600))
        await store.save(article("custom", source: custom.source, title: "Știre din sursa proprie"), at: now.addingTimeInterval(-60))
        await store.markRead(id: full.id, at: now.addingTimeInterval(-30))
        await store.storeAlertSettings(AlertSettings(isEnabled: true, keywords: ["cutremur", "Iași"], watchedSources: [.hotnews, custom.source],
                                                     matchMode: .keywordInSources, quietHours: QuietHours(startHour: 22, endHour: 7), backgroundCheck: .thirty))
    }

    static func customSource() -> CustomSource {
        let host = "backup-\(UUID().uuidString.prefix(6).lowercased()).ro"
        return CustomSource(id: "custom:" + host.replacing(".", with: "-"), name: "Sursa Mea", feedURL: url("https://\(host)/feed"),
                            siteURL: url("https://\(host)/"), logoURL: url("https://\(host)/logo.png"), logoFilename: "local.png",
                            accentHex: "#112233", isWordPress: true, isEnabled: false, addedAt: now)
    }

    @Test("A story dated only by its day comes back without an hour, in the list and in the Reader")
    func dayOnly() async throws {
        let (store, a) = try Self.temporaryStore(), (other, b) = try Self.temporaryStore()
        defer { [a, b].forEach { try? FileManager.default.removeItem(at: $0) } }
        let day = try #require(CalendarDay(year: 2009, month: 5, day: 14)).start
        var story = Self.article("protv-2009", source: .protv, title: "O știre din 2009")
        story.publishedAt = day
        story.datePrecision = .day
        await store.storeExtracted(ExtractedArticle(title: story.title, publishedAt: day, publishedPrecision: .day, blocks: Self.blocks, method: .sourceRules),
                                   for: story)
        await store.save(story, at: Self.now)

        let backup = try BackupCodec.decode(try BackupCodec.encode(await store.backup(settings: .init(), now: Self.now)))
        _ = try await other.importBackup(backup, mode: .merge, now: Self.now)
        #expect(await other.savedEntries().first?.article.effectiveDatePrecision == .day)
        #expect(await other.extracted(id: story.id)?.verifiedDate == VerifiedDate(date: day, precision: .day))
    }

    @Test("Export, then import into an empty app: everything is back, readable and searchable")
    func roundTrip() async throws {
        let (store, a) = try Self.temporaryStore(), (other, b) = try Self.temporaryStore()
        defer { [a, b].forEach { try? FileManager.default.removeItem(at: $0) } }
        let custom = Self.customSource()
        try await Self.filled(store, custom: custom)
        var settings = NewsBackup.Settings()
        settings.refreshIntervalMinutes = 15
        settings.quickFilters = .init(hardNewsOnly: true, hideRead: false)

        let data = try BackupCodec.encode(await store.backup(settings: settings, now: Self.now))
        let backup = try BackupCodec.decode(data)
        #expect(try BackupCodec.encode(backup) == data)
        #expect(backup.settings == settings && backup.platform == "macos" && backup.schemaVersion == 1)
        #expect(backup.contents == "2 articole salvate, o sursă custom, 2 cuvinte-cheie alerte, un articol citit, setări")

        let result = try await other.importBackup(backup, mode: .merge, now: Self.now)
        #expect(result.savedAdded == 2 && result.sourcesAdded == 1 && result.readsAdded == 1)
        let before = await store.savedEntries(), after = await other.savedEntries()
        #expect(after.map(\.id) == before.map(\.id))
        for (x, y) in zip(before, after) {
            #expect(x.article.title == y.article.title && x.article.author == y.article.author && x.article.source == y.article.source)
            #expect(x.article.datePrecision == y.article.datePrecision && x.article.category == y.article.category)
            #expect(abs(x.date.timeIntervalSince(y.date)) < 0.01 && abs(x.article.publishedAt.timeIntervalSince(y.article.publishedAt)) < 0.01)
        }
        let restored = try #require(await other.extracted(id: before[1].id))
        #expect(restored.blocks == Self.blocks)
        #expect(!restored.isCurrentFormat)
        let source = try #require(await other.customSources().first)
        #expect(source.id == custom.id && source.accentHex == "#112233" && source.isWordPress && !source.isEnabled)
        #expect(source.logoFilename == nil && source.logoURL == custom.logoURL)
        #expect(await other.readIDs() == store.readIDs())

        // FTS5: headline, body text, author and the custom outlet's name.
        for text in ["harta seismica", "seismologii", "ana pop", "sursa mea"] {
            #expect(await !other.searchLocal(SearchQuery(text: text)).isEmpty, "\(text)")
        }
        #expect(await other.isSearchIndexConsistent())
        // Restored text of saved articles survives cleanup.
        await other.prune(now: Self.now.addingTimeInterval(90 * 86_400))
        #expect(await other.hasIndexedBody(id: before[1].id))
    }

    @Test("Importing twice, or over an article already saved, duplicates nothing and keeps local data")
    func duplicates() async throws {
        let (store, a) = try Self.temporaryStore(), (other, b) = try Self.temporaryStore()
        defer { [a, b].forEach { try? FileManager.default.removeItem(at: $0) } }
        let custom = Self.customSource()
        try await Self.filled(store, custom: custom)
        let backup = await store.backup(settings: .init(), now: Self.now)

        // Same feed added here under another id and name; the article saved earlier, with no text.
        var local = custom
        local.id += "-x"
        local.name = "Numele meu"
        await other.upsertCustomSource(local)
        let mine = Self.article("harta", title: "Titlul meu")
        await other.save(mine, at: Self.now.addingTimeInterval(-999_999))
        await other.markRead(id: mine.id, at: Self.now)

        let first = try await other.importBackup(backup, mode: .merge, now: Self.now)
        #expect(first.savedAdded == 1 && first.savedKept == 1 && first.sourcesAdded == 0 && first.readsAdded == 0)
        #expect(first.sourceIDs == [custom.id: local.id])
        let second = try await other.importBackup(backup, mode: .merge, now: Self.now)
        #expect(second.savedAdded == 0 && second.savedKept == 2 && second.sourcesAdded == 0)

        let saved = await other.savedEntries()
        #expect(saved.count == 2)
        let kept = try #require(saved.first { $0.id == mine.id })
        #expect(kept.article.title == "Titlul meu" && kept.date == Self.now.addingTimeInterval(-999_999))
        #expect(await other.extracted(id: mine.id)?.blocks == Self.blocks)
        #expect(saved.contains { $0.article.source.rawValue == local.id })
        #expect(await other.customSources().map(\.name) == ["Numele meu"])
        #expect(await other.readDate(id: mine.id) == Self.now)

        _ = try await other.importBackup(backup, mode: .replaceSettings, now: Self.now)
        #expect(await other.customSources().map(\.name) == ["Sursa Mea"])
        #expect(await other.customSources().first?.logoFilename == "local.png")
        #expect(await other.savedEntries().count == 2)
    }

    @Test("Smart folders travel: added once, kept when merging, taken when replacing, mapped to the local source")
    func smartFolders() async throws {
        let (store, a) = try Self.temporaryStore(), (other, b) = try Self.temporaryStore()
        defer { [a, b].forEach { try? FileManager.default.removeItem(at: $0) } }
        let custom = Self.customSource()
        CustomSourceRegistry.shared.upsert(custom)
        await store.upsertCustomSource(custom)
        await store.upsertSmartFolder(SmartFolder(id: "f1", name: "Buget", query: "buget", sourceIDs: [custom.id], createdAt: Self.now))
        await store.upsertSmartFolder(SmartFolder(id: "f2", name: "Sănătate", query: "sanatate", createdAt: Self.now))
        let backup = try BackupCodec.decode(try BackupCodec.encode(await store.backup(settings: .init(), now: Self.now)))
        #expect(backup.contents.contains("2 dosare inteligente"))

        var local = custom
        local.id += "-x"
        await other.upsertCustomSource(local)
        // Made by hand here too, under another id.
        await other.upsertSmartFolder(SmartFolder(id: "mine", name: "Sănătate", query: "sanatate", createdAt: Self.now))
        let first = try await other.importBackup(backup, mode: .merge, now: Self.now)
        #expect(first.foldersAdded == 1)
        #expect(await other.smartFolders().map(\.id) == ["mine", "f1"])
        #expect(await other.smartFolder(id: "f1")?.sourceIDs == [local.id])

        await other.upsertSmartFolder(SmartFolder(id: "f1", name: "Numele meu", query: "buget", createdAt: Self.now))
        #expect(try await other.importBackup(backup, mode: .merge, now: Self.now).foldersAdded == 0)
        #expect(await other.smartFolder(id: "f1")?.name == "Numele meu")
        _ = try await other.importBackup(backup, mode: .replaceSettings, now: Self.now)
        #expect(await other.smartFolder(id: "f1")?.name == "Buget")
    }

    @Test("What a restore brings back survives the next sync, although it was deleted here before")
    func restoreAfterDeletion() async throws {
        let (store, a) = try Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: a) }
        let article = Self.article("sters", title: "Articol șters")
        await store.save(article, at: Self.now.addingTimeInterval(-3_600))
        await store.markRead(id: article.id, at: Self.now.addingTimeInterval(-3_600))
        await store.upsertSmartFolder(SmartFolder(id: "f", name: "Buget", query: "buget", createdAt: Self.now))
        let backup = await store.backup(settings: .init(), now: Self.now)
        await store.unsave(id: article.id)
        await store.markUnread(id: article.id)
        await store.deleteSmartFolder(id: "f")
        // The shared file knows about the deletions.
        let shared = await store.synchronize(with: nil, settings: [:]).payload
        #expect(await store.savedEntries().isEmpty)

        let result = try await store.importBackup(backup, mode: .merge)
        #expect(result.savedAdded == 1 && result.readsAdded == 1 && result.foldersAdded == 1)
        _ = await store.synchronize(with: shared, settings: [:])
        #expect(await store.savedEntries().map(\.id) == [article.id])
        #expect(await store.readIDs() == [article.id])
        #expect(await store.smartFolders().map(\.id) == ["f"])
    }

    @Test("A page saved from any other site keeps its identity")
    func externalPage() async throws {
        let (store, a) = try Self.temporaryStore(), (other, b) = try Self.temporaryStore()
        defer { [a, b].forEach { try? FileManager.default.removeItem(at: $0) } }
        let page = Self.url("https://www.nytimes.com/2026/12/20/world/story.html?id=7")
        let source = try #require(NewsSource(rawValue: "web:nytimes.com"))
        await store.save(Article(id: ExternalURL.articleID(for: page), source: source, title: "Story", summary: "", url: page, imageURL: nil,
                                 publishedAt: Self.now, category: .extern, rawCategory: nil, isNoise: false))
        let backup = try BackupCodec.decode(try BackupCodec.encode(await store.backup(settings: .init(), now: Self.now)))
        _ = try await other.importBackup(backup, mode: .merge)
        #expect(await other.savedEntries().map(\.id) == store.savedEntries().map(\.id))
    }

    @Test("Alert rules: merge adds, replace takes the file's; neither flips the master switch")
    func alerts() {
        var file = NewsBackup.Alerts()
        file.isEnabled = true
        file.keywords = ["IAȘI", "cutremur"]
        file.watchedSources = ["hotnews", "custom:vechi", "necunoscut"]
        file.matchMode = "keywordInSources"
        file.quietHours = QuietHours(startHour: 23, endHour: 6)
        let current = AlertSettings(keywords: ["Iași"], watchedSources: [.digi24])
        let ids = ["custom:vechi": "custom:nou"]
        let merged = file.applied(to: current, mode: .merge, sourceIDs: ids)
        #expect(merged.keywords == ["Iași", "cutremur"] && !merged.isEnabled && merged.quietHours == nil && merged.matchMode == .keywordOrSource)
        #expect(Set(merged.watchedSources.map(\.rawValue)) == ["digi24", "hotnews", "custom:nou"])
        let replaced = file.applied(to: current, mode: .replaceSettings, sourceIDs: ids)
        #expect(replaced.keywords == ["IAȘI", "cutremur"] && !replaced.isEnabled && replaced.quietHours?.startHour == 23)
        #expect(Set(replaced.watchedSources.map(\.rawValue)) == ["hotnews", "custom:nou"])
    }

    static func minimal(_ extra: String = "", app: String = "NewsRO", version: Int = 1, saved: String = "[]", sources: String = "[]") -> Data {
        Data("""
        {"app":"\(app)","schemaVersion":\(version),"exportedAt":"2026-12-20T12:00:00.1234567Z","platform":"windows","settings":{"viitor":1},
         "alerts":{"isEnabled":false,"keywords":[],"watchedSources":[],"matchMode":"keywordOrSource"},
         "customSources":\(sources),"savedArticles":\(saved),"readHistory":[]\(extra)}
        """.utf8)
    }

    @Test("A file written on Windows is accepted: BOM, seven fraction digits, unknown fields")
    func windowsFile() throws {
        let saved = """
        [{"canonicalURL":"https://digi24.ro/a","url":"https://www.digi24.ro/a","source":"digi24","title":"T","summary":"","category":"noua","publishedAt":"2026-12-19T10:00:00+02:00",
          "hasVerifiedDate":true,"savedAt":"2026-12-20T10:00:00Z","bodyText":"Unu.\\nDoi.","blocks":[{"type":"viitor"}]}]
        """
        let backup = try BackupCodec.decode(Data([0xEF, 0xBB, 0xBF]) + Self.minimal(",\"nou\":true", saved: saved))
        #expect(abs(backup.exportedAt.timeIntervalSince1970 - 1_797_768_000.1234567) < 0.001)
        let item = try #require(backup.savedArticles.first)
        #expect(item.extracted?.blocks == [.paragraph("Unu."), .paragraph("Doi.")])
        #expect(item.article(sourceIDs: [:])?.category == .divers)
    }

    @Test("Anything else is refused before the database is touched")
    func invalid() {
        func error(_ data: Data) -> BackupError? {
            do { _ = try BackupCodec.decode(data); return nil } catch { return error as? BackupError }
        }
        #expect(error(Data("nu e json".utf8)) == .notJSON)
        #expect(error(Data("[1,2]".utf8)) == .notNewsRo)
        #expect(error(Self.minimal(app: "AltApp")) == .notNewsRo)
        #expect(error(Self.minimal(version: 2)) == .newerVersion(2))
        #expect(error(Self.minimal(version: 0)) != nil)
        #expect(error(Data(Self.minimal().dropLast(20))) == .notJSON)
        #expect(error(Self.minimal(saved: #"[{"title":"x"}]"#)) == .damaged("lipsește câmpul „savedArticles[1].canonicalURL”"))
        let script = #"[{"canonicalURL":"a","url":"file:///etc/passwd","source":"digi24","title":"T","summary":"","category":"x","publishedAt":"2026-12-19T10:00:00Z","hasVerifiedDate":true,"savedAt":"2026-12-19T10:00:00Z"}]"#
        #expect(error(Self.minimal(saved: script)) == .damaged("articolul „T” nu este valid"))
        let source = #"[{"id":"digi24","name":"Fals","feedURL":"https://a.ro/feed","siteURL":"https://a.ro","isWordPress":false,"isEnabled":true}]"#
        #expect(error(Self.minimal(sources: source)) == .damaged("sursa „Fals” nu este validă"))
    }

    @Test("Default file name")
    func name() {
        #expect(BackupCodec.fileName(for: Self.now) == "NewsRO-Backup-2026-12-20.json")
    }
}
