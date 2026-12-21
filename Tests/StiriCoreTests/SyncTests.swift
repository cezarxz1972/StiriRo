import Foundation
import Testing
@testable import StiriCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }

private func article(_ id: String, title: String? = nil, url: String? = nil) -> Article {
    Article(id: id, source: .digi24, title: title ?? "Titlu \(id)", summary: "Rezumat", url: URL(string: url ?? "https://www.digi24.ro/\(id)")!,
            imageURL: nil, publishedAt: at(-3600), category: .actualitate, rawCategory: nil, isNoise: false)
}

private func text(_ body: String) -> ExtractedArticle {
    ExtractedArticle(title: "T", blocks: [.paragraph(body)], method: .readability)
}

private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "sync-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func makeStore() throws -> ArticleStore { try ArticleStore(fileURL: temporaryFolder().appending(path: "t.sqlite")) }

@Suite("Sync merge")
struct SyncMergeTests {
    /// Small seeded generator: failures reproduce.
    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    private func randomPayload(_ generator: inout Generator) -> SyncPayload {
        var payload = SyncPayload()
        for index in 0..<8 where Bool.random(using: &generator) {
            let id = "a\(index)", date = at(Double(Int.random(in: 0...3, using: &generator)))
            payload.savedArticles.append(Bool.random(using: &generator) ? SyncRecord(id: id, deletedAt: date) : SyncRecord(
                id: id, updatedAt: date, value: SyncedArticle(
                    article: article(id, title: "v\(Int.random(in: 0...2, using: &generator))"),
                    content: Bool.random(using: &generator) ? text("t\(Int.random(in: 0...2, using: &generator))") : nil,
                    contentDate: at(Double(Int.random(in: 0...2, using: &generator))))))
            payload.settings.append(SyncRecord(id: id, updatedAt: date, value: .number(Double.random(in: 0...1, using: &generator).rounded())))
        }
        return payload
    }

    @Test("Commutative and idempotent on 300 random pairs; associative for whole-value records")
    func laws() {
        var generator = Generator(state: 7)
        for _ in 0..<300 {
            let a = randomPayload(&generator), b = randomPayload(&generator), c = randomPayload(&generator)
            let ab = SyncPayload.merge(a, b, now: at(10))
            #expect(ab == SyncPayload.merge(b, a, now: at(10)))
            #expect(SyncPayload.merge(ab, ab, now: at(10)) == ab)
            #expect(SyncPayload.merge(ab, b, now: at(10)) == ab)
            #expect(SyncPayload.merge(ab, c, now: at(10)).settings == SyncPayload.merge(a, SyncPayload.merge(b, c, now: at(10)), now: at(10)).settings)
        }
    }

    @Test("Newest edit wins; a deletion beats older edits, loses to newer ones and wins a tie")
    func lastWriterWins() {
        let old = SyncRecord(id: "x", updatedAt: at(0), value: SyncSettingValue.bool(true))
        let new = SyncRecord(id: "x", updatedAt: at(5), value: SyncSettingValue.bool(false))
        #expect(SyncRecord.merge(old, new) == new)
        #expect(SyncRecord.merge(old, SyncRecord(id: "x", deletedAt: at(1))).isDeleted)
        #expect(!SyncRecord.merge(new, SyncRecord(id: "x", deletedAt: at(1))).isDeleted)
        #expect(SyncRecord.merge(new, SyncRecord(id: "x", deletedAt: at(5))).isDeleted)
    }

    @Test("The winner keeps the only offline text, and the newest of two")
    func offlineText() {
        let bare = SyncRecord(id: "a", updatedAt: at(9), value: SyncedArticle(article: article("a")))
        let first = SyncRecord(id: "a", updatedAt: at(1), value: SyncedArticle(article: article("a"), content: text("vechi"), contentDate: at(1)))
        let second = SyncRecord(id: "a", updatedAt: at(2), value: SyncedArticle(article: article("a"), content: text("nou"), contentDate: at(4)))
        let merged = SyncRecord.merge(bare, first)
        #expect(merged.updatedAt == at(9))
        #expect(merged.value?.content == text("vechi"))
        #expect(SyncRecord.merge(SyncRecord(id: "a", updatedAt: at(3), value: first.value!), second).value?.content == text("nou"))
    }

    @Test("Tombstones live 90 days; history keeps the newest 2,000")
    func bounds() {
        var payload = SyncPayload()
        payload.savedArticles = [SyncRecord(id: "a", deletedAt: at(0))]
        payload.readMarks = (0..<2500).map { SyncRecord(id: "r\($0)", updatedAt: at(Double($0)), value: SyncedReadMark()) }
        let day: TimeInterval = 24 * 3600
        let merged = SyncPayload.merge(payload, SyncPayload(), now: at(89 * day))
        #expect(merged.savedArticles.count == 1)
        #expect(merged.readMarks.count == 2000)
        #expect(merged.readMarks.map(\.updatedAt).min() == at(500))
        #expect(SyncPayload.merge(payload, SyncPayload(), now: at(91 * day)).savedArticles.isEmpty)
    }

    @Test("The file round-trips exactly; damaged and newer files are refused")
    func file() throws {
        var payload = SyncPayload()
        payload.savedArticles = [SyncRecord(id: "a", updatedAt: Date(timeIntervalSince1970: 1_800_000_000.123_456), value: SyncedArticle(article: article("a"), content: text("ș")))]
        payload.settings = [SyncRecord(id: "b", updatedAt: at(1), value: .bool(true)), SyncRecord(id: "n", updatedAt: at(1), value: .number(1)),
                            SyncRecord(id: "s", updatedAt: at(1), value: .strings(["x"])), SyncRecord(id: "z", deletedAt: at(2))]
        payload.alerts = [SyncRecord(id: "alerts", updatedAt: at(1), value: AlertSettings(isEnabled: true, keywords: ["buget"], watchedSources: [.digi24, .protv]))]
        #expect(try SyncPayload.decode(payload.encoded()) == payload)
        #expect(throws: SyncError.corruptFile) { try SyncPayload.decode(Data("{\"formatVersion\":1,\"saved".utf8)) }
        #expect(throws: SyncError.corruptFile) { try SyncPayload.decode(Data("{\"formatVersion\":1}".utf8)) }
        #expect(throws: SyncError.newerFormat) { try SyncPayload.decode(Data("{\"formatVersion\":2}".utf8)) }
    }

    @Test("Romanian status")
    func summary() {
        var report = SyncReport()
        #expect(report.summary == "Totul era deja la zi")
        report.imported = 3
        report.exported = 12
        report.conflicts = 1
        #expect(report.summary == "Primite 3 · trimise 12 · 1 conflict rezolvat")
    }
}

@Suite("Folder sync between two Macs")
struct FolderSyncTests {
    private struct Mac {
        let store: ArticleStore
        let service: FolderSyncService
        let folder: URL
        @discardableResult
        func sync(_ settings: [String: SyncSettingValue] = [:]) async throws -> SyncReport {
            try await service.synchronize(folder: folder, settings: settings)
        }
    }

    private func pair() throws -> (Mac, Mac, URL) {
        let folder = try temporaryFolder()
        func mac() throws -> Mac {
            let store = try makeStore()
            return Mac(store: store, service: FolderSyncService(store: store, access: PlainSyncFileAccess()), folder: folder)
        }
        return (try mac(), try mac(), folder.appending(path: FolderSyncService.fileName))
    }

    @Test("Everything reaches the second Mac, and a third pass writes nothing")
    func fullTrip() async throws {
        let (a, b, file) = try pair()
        await a.store.saveExternal(article("s1"), content: text("Text păstrat offline despre buget"))
        await a.store.recordRead(article("h1"))
        await a.store.markRead(id: "r1")
        await a.store.upsertSmartFolder(SmartFolder(id: "f1", name: "Buget", query: "buget"))
        await a.store.upsertCustomSource(CustomSource(id: "custom:g4-ro", name: "G4", feedURL: URL(string: "https://g4.ro/feed")!, siteURL: URL(string: "https://g4.ro")!,
                                                      logoFilename: "g4.png", isEnabled: false))
        await a.store.storeAlertSettings(AlertSettings(isEnabled: true, keywords: ["guvern"]))
        let sent = try await a.sync(["hideNoise": .bool(false)])
        #expect(sent.exported == 8)
        #expect(sent.changes.isEmpty)

        let got = try await b.sync(["hideNoise": .bool(true)])
        #expect(got.imported == 8)
        #expect(got.exported == 0)
        #expect(got.changes.library && got.changes.reads && got.changes.smartFolders && got.changes.customSources && got.changes.alerts)
        #expect(got.changes.settings == ["hideNoise": .bool(false)])
        #expect(await b.store.savedEntries().map(\.id) == ["s1"])
        #expect(await b.store.extracted(id: "s1") == text("Text păstrat offline despre buget"))
        #expect(await b.store.searchLocal(SearchQuery(text: "pastrat offline")).map(\.id) == ["s1"])
        #expect(await b.store.historyEntries().map(\.id) == ["h1"])
        #expect(await b.store.readIDs() == ["h1", "r1"])
        #expect(await b.store.smartFolders().map(\.name) == ["Buget"])
        #expect(await b.store.customSources().first?.logoFilename == nil)
        #expect(await b.store.alertSettings().keywords == ["guvern"])

        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        for mac in [a, b, a] {
            let settings: [String: SyncSettingValue] = ["hideNoise": .bool(false)]
            #expect(try await mac.sync(settings) == SyncReport())
        }
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date == before)
    }

    @Test("Deletions travel, newer edits survive them, and pruning is not a deletion")
    func deletions() async throws {
        let (a, b, _) = try pair()
        await a.store.save(article("s1"))
        await a.store.save(article("s2"))
        await a.store.recordRead(article("h1"))
        await a.store.recordRead(article("old"), at: .now.addingTimeInterval(-6 * 24 * 3600))
        try await a.sync()
        try await b.sync()
        await b.store.unsave(id: "s1")
        await b.store.clearHistory()
        await b.store.markUnread(id: "h1")
        try await b.sync()
        // Edited again on A after B deleted it.
        await a.store.save(article("s2"), at: .now.addingTimeInterval(1))
        try await a.sync()
        #expect(await a.store.savedEntries().map(\.id) == ["s2"])
        #expect(await a.store.historyEntries().isEmpty)
        #expect(await a.store.readIDs() == ["old"])

        // Automatic cleaning drops the row on one Mac only; nothing is announced to the other.
        await a.store.recordRead(article("h2"), at: .now.addingTimeInterval(-6 * 24 * 3600))
        try await a.sync()
        try await b.sync()
        #expect(await b.store.historyEntries().map(\.id) == ["h2"])
        await a.store.prune(now: .now.addingTimeInterval(2 * 24 * 3600))
        #expect(await a.store.historyEntries().isEmpty)
        #expect(await a.store.syncPayload(settings: [:]).readHistory.filter { $0.id == "h2" }.isEmpty)
    }

    @Test("Both Macs' folders, sources and preferences are joined")
    func joined() async throws {
        let (a, b, _) = try pair()
        await a.store.upsertSmartFolder(SmartFolder(id: "f1", name: "A", query: "a"))
        await b.store.upsertSmartFolder(SmartFolder(id: "f2", name: "B", query: "b"))
        try await a.sync(["scale": .number(1), "noise": .bool(true)])
        try await b.sync(["scale": .number(1), "noise": .bool(true)])
        await a.store.noteSettingChanged("scale")
        await b.store.noteSettingChanged("noise")
        try await a.sync(["scale": .number(1.4), "noise": .bool(true)])
        let onB = try await b.sync(["scale": .number(1), "noise": .bool(false)])
        #expect(onB.changes.settings == ["scale": .number(1.4)])
        let onA = try await a.sync(["scale": .number(1.4), "noise": .bool(true)])
        #expect(onA.changes.settings == ["noise": .bool(false)])
        #expect(await a.store.smartFolders().count == 2)
        #expect(await b.store.smartFolders().count == 2)
        // Reordering is an edit, deleting too.
        await a.store.reorderSmartFolders(["f2", "f1"])
        await a.store.deleteSmartFolder(id: "f1")
        try await a.sync()
        try await b.sync()
        #expect(await b.store.smartFolders().map(\.id) == ["f2"])
    }

    @Test("Watch-lists made before the Macs met are joined; unchanged rules are not a change")
    func alertsMeet() async throws {
        let (a, b, _) = try pair()
        await a.store.putAlertSettings(AlertSettings(isEnabled: true, keywords: ["guvern"]))
        await b.store.putAlertSettings(AlertSettings(keywords: ["cutremur"], watchedSources: [.protv]))
        try await a.sync()
        #expect(try await b.sync().changes.alerts)
        try await a.sync()
        for mac in [a, b] {
            let rules = await mac.store.alertSettings()
            #expect(rules.keywords == ["guvern", "cutremur"])
            #expect(rules.isEnabled && rules.watchedSources == [.protv])
        }
        await a.store.storeAlertSettings(a.store.alertSettings())
        #expect(try await a.sync() == SyncReport())
    }

    @Test("Damaged, newer and missing files or folders change nothing")
    func refusals() async throws {
        let (a, _, file) = try pair()
        await a.store.save(article("s1"))
        for (content, error) in [("{oops", SyncError.corruptFile), ("{\"formatVersion\":99}", .newerFormat)] {
            try Data(content.utf8).write(to: file)
            await #expect(throws: error) { try await a.sync() }
            #expect(try String(contentsOf: file, encoding: .utf8) == content)
        }
        let gone = FolderSyncService(store: a.store, access: PlainSyncFileAccess())
        await #expect(throws: SyncError.folderMissing) { try await gone.synchronize(folder: URL(filePath: "/tmp/nu-exista-\(UUID())"), settings: [:]) }
        #expect(await a.store.savedEntries().count == 1)
    }

    @Test("Addresses that are not web pages are never taken from the file")
    func hostileValues() async throws {
        let (a, _, file) = try pair()
        var payload = SyncPayload()
        payload.savedArticles = [SyncRecord(id: "x", updatedAt: .now, value: SyncedArticle(article: article("x", url: "file:///etc/passwd")))]
        payload.customSources = [SyncRecord(id: "../x", updatedAt: .now, value: CustomSource(id: "../x", name: "x", feedURL: URL(string: "https://x.ro")!, siteURL: URL(string: "https://x.ro")!))]
        try payload.encoded().write(to: file)
        #expect(try await a.sync().imported == 0)
        #expect(await a.store.savedEntries().isEmpty)
        #expect(await a.store.customSources().isEmpty)
    }

    /// A file another Mac changes right after our first read, with an iCloud conflict version.
    private final class BusyAccess: SyncFileAccess, @unchecked Sendable {
        let plain = PlainSyncFileAccess()
        var intruder: Data?
        var conflicts: [(url: URL, data: Data)] = []
        private(set) var settled: [URL] = []

        func read(_ file: URL) throws -> SyncFileContents {
            var contents = try plain.read(file)
            contents.conflicts = conflicts
            if let intruder {
                self.intruder = nil
                try intruder.write(to: file)
            }
            return contents
        }

        func write(_ data: Data, to file: URL, stamp: String?, merged: [URL]) throws {
            try plain.write(data, to: file, stamp: stamp, merged: merged)
            settled += merged
            conflicts = []
        }
    }

    @Test("A write that raced ours is merged, not overwritten; conflict versions are merged and settled")
    func races() async throws {
        let store = try makeStore(), folder = try temporaryFolder(), access = BusyAccess()
        await store.save(article("mine"))
        func other(_ id: String) throws -> Data {
            var payload = SyncPayload()
            payload.savedArticles = [SyncRecord(id: id, updatedAt: .now, value: SyncedArticle(article: article(id)))]
            return try payload.encoded()
        }
        access.intruder = try other("raced")
        access.conflicts = [(url: URL(filePath: "/tmp/v2"), data: try other("conflict"))]
        let report = try await FolderSyncService(store: store, access: access).synchronize(folder: folder, settings: [:])
        #expect(report.conflicts == 1)
        #expect(access.settled == [URL(filePath: "/tmp/v2")])
        #expect(Set(await store.savedEntries().map(\.id)) == ["mine", "raced", "conflict"])
        let written = try SyncPayload.decode(Data(contentsOf: folder.appending(path: FolderSyncService.fileName)))
        #expect(written.savedArticles.map(\.id) == ["conflict", "mine", "raced"])
    }

    @Test("Only the user's changes notify the observer")
    func observer() async throws {
        let (a, b, _) = try pair()
        await a.store.save(article("s1"))
        try await a.sync()
        try await confirmation(expectedCount: 0) { confirm in
            await b.store.setSyncObserver { confirm() }
            try await b.sync()
            await b.store.prune()
        }
        await confirmation(expectedCount: 2) { confirm in
            await b.store.setSyncObserver { confirm() }
            await b.store.unsave(id: "s1")
            await b.store.markRead(id: "z")
        }
    }
}
