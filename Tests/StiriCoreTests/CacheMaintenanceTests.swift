import Foundation
import Testing
@testable import StiriCore

@Suite("Storage caps and automatic cleanup")
struct CacheMaintenanceTests {
    private let now = Date(timeIntervalSince1970: 1_797_200_000)

    @Test("Periodic trigger: interval, cap, manual mode and Low Power Mode")
    func policy() {
        func run(_ trigger: CacheMaintenancePolicy.Trigger = .launch, _ interval: AutoClearInterval = .every3Days,
                 last: Double? = 0, usage: Int = 10, cap: Int = 100, lowPower: Bool = false) -> Bool {
            CacheMaintenancePolicy.shouldRun(trigger: trigger, interval: interval,
                                             lastRun: last.map { now.addingTimeInterval(-$0 * 3600) }, now: now,
                                             usageBytes: usage, capBytes: cap, lowPowerMode: lowPower)
        }
        #expect(run(last: nil))                       // never cleaned: due
        #expect(!run(last: 71))                       // 3 days not yet elapsed
        #expect(run(last: 72))
        #expect(run(.background, .daily, last: 25))
        #expect(!run(.background, .daily, last: 23))
        #expect(!run(.background, .weekly, last: 24 * 6))
        #expect(run(.background, .weekly, last: 24 * 7))
        #expect(!run(.launch, .manual, last: 24 * 365))  // manual: never on a schedule
        #expect(run(.launch, .manual, last: 1, usage: 101))  // …but the cap still applies
        #expect(run(.manual, .manual, last: 0))          // button always runs
        // Low Power Mode skips unless more than 120 % of the cap.
        #expect(!run(.background, .daily, last: 48, usage: 50, lowPower: true))
        #expect(!run(.background, .daily, last: 48, usage: 115, lowPower: true))
        #expect(run(.background, .daily, last: 48, usage: 121, lowPower: true))
    }

    @Test("Storage limits split into database and image budgets")
    func budgets() {
        #expect(StorageLimit.mb60.budget.databaseBytes == 35 * 1024 * 1024)
        #expect(StorageLimit.mb60.budget.imageBytes == 25 * 1024 * 1024)
        for limit in StorageLimit.allCases {
            let budget = limit.budget
            #expect(budget.imageBytes <= 25 * 1024 * 1024)
            #expect(budget.databaseBytes + budget.imageBytes <= budget.totalBytes)
        }
        #expect(AutoClearInterval.every3Days.seconds == 259_200)
        #expect(AutoClearInterval.manual.seconds == nil)
    }

    @Test("Thumbnails unused for 3 days are evicted; the size cap evicts least recently used")
    func thumbnailTTL() throws {
        let directory = URL.temporaryDirectory.appending(path: "stiri-janitor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let blob = Data(repeating: 1, count: 1000)
        func write(_ name: String, daysAgo: Double) throws {
            let file = directory.appending(path: name)
            try blob.write(to: file)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-daysAgo * 86400)],
                                                  ofItemAtPath: file.path(percentEncoded: false))
        }
        try write("old1", daysAgo: 4)
        try write("old2", daysAgo: 3.5)
        try write("a", daysAgo: 2)
        try write("b", daysAgo: 1)
        try write("c", daysAgo: 0.1)
        let ttl = CacheDirectoryJanitor.evict(directory, maxBytes: 10_000, ttl: 3 * 86400, now: now)
        #expect(ttl.filesRemoved == 2)
        #expect(CacheDirectoryJanitor.totalBytes(directory) == 3000)
        let cap = CacheDirectoryJanitor.evict(directory, maxBytes: 2000, ttl: 3 * 86400, now: now)
        #expect(cap.filesRemoved == 1)
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "a").path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "c").path(percentEncoded: false)))
    }

    @Test("Stale temporary files go; the image folder and fresh files stay")
    func staleFiles() throws {
        let root = URL.temporaryDirectory.appending(path: "stiri-root-\(UUID().uuidString)")
        let images = root.appending(path: "Images")
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        let stale = root.appending(path: "download.tmp")
        let fresh = root.appending(path: "fresh.tmp")
        try Data("x".utf8).write(to: stale)
        try Data("y".utf8).write(to: fresh)
        let old = now.addingTimeInterval(-3 * 86400)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: stale.path(percentEncoded: false))
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: images.path(percentEncoded: false))
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: fresh.path(percentEncoded: false))
        let report = CacheDirectoryJanitor.removeStale(in: root, keeping: ["Images"], olderThan: 86400, now: now)
        #expect(report.filesRemoved == 1)
        #expect(FileManager.default.fileExists(atPath: images.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: fresh.path(percentEncoded: false)))
    }

    @Test("A cleanup pass trims images, clears HTTP/web, prunes old unsaved bodies, keeps saved, records the time")
    func fullPass() async throws {
        let base = URL.temporaryDirectory.appending(path: "stiri-maint-\(UUID().uuidString)")
        let store = try ArticleStore(fileURL: base.appending(path: "db.sqlite"))
        let images = base.appending(path: "Images")
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        let thumb = images.appending(path: "thumb")
        try Data(repeating: 2, count: 500).write(to: thumb)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-5 * 86400)], ofItemAtPath: thumb.path(percentEncoded: false))

        let saved = Fixture.article("Salvat", source: .digi24)
        let opened = Fixture.article("Deschis demult", source: .hotnews)
        let body = ExtractedArticle(title: "x", blocks: [.paragraph("Corp de articol.")], method: .sourceRules)
        await store.save(saved)
        await store.indexBody(body, for: saved, now: now.addingTimeInterval(-20 * 86400))
        await store.indexBody(body, for: opened, now: now.addingTimeInterval(-20 * 86400))

        let cleared = Counter()
        let layer = CacheLayer(bytes: { 1234 }, trim: { _, _ in 0 }, clear: { await cleared.bump() })
        let service = CacheMaintenanceService(store: store, images: .directory(images, ttl: StorageBudget.imageTTL),
                                              http: layer, web: layer, cacheRoot: base, keepInCacheRoot: ["Images", "db.sqlite", "db.sqlite-wal", "db.sqlite-shm"])
        #expect(await service.usage().lastCleanup == nil)
        let report = try #require(await service.runIfDue(trigger: .launch, interval: .every3Days, limit: .mb60, lowPowerMode: false, now: now))
        #expect(report.imagesRemoved == 1)
        #expect(report.bodiesStripped >= 1)
        #expect(await cleared.value == 2)
        #expect(await store.hasIndexedBody(id: saved.id))
        #expect(!(await store.hasIndexedBody(id: opened.id)))
        #expect(await store.savedEntries().map(\.id) == [saved.id])
        #expect(await service.usage().lastCleanup == now)
        #expect(await store.walBytes() == 0)
        // Just ran: not due again an hour later, but the manual button always runs.
        #expect(await service.runIfDue(trigger: .background, interval: .every3Days, limit: .mb60, lowPowerMode: false,
                                       now: now.addingTimeInterval(3600)) == nil)
        #expect(await service.runIfDue(trigger: .manual, interval: .manual, limit: .mb60, lowPowerMode: false,
                                       now: now.addingTimeInterval(3600)) != nil)
    }
}

actor Counter {
    private(set) var value = 0
    func bump() { value += 1 }
}
