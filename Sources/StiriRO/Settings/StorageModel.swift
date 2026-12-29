import AppKit
import Foundation
import Observation
import StiriCore
import WebKit

/// Live WKWebViews (web mode, video embeds). Cache clearing skips WebKit while any is alive.
@MainActor
enum WebActivity {
    private(set) static var activeCount = 0
    static func begin() { activeCount += 1 }
    static func end() { activeCount = max(0, activeCount - 1) }
}

/// Settings › Stocare: disk usage, automatic cleanup preferences and manual actions.
///
/// Automatic cleanup never runs on a timer or wakes the Mac: it is evaluated only 5 s after
/// launch (on a `.utility` task) and when the app goes to the background or quits, and does
/// work only when the chosen interval elapsed or the storage limit is exceeded (in Low Power
/// Mode only above 120 % of the limit).
@Observable
@MainActor
final class StorageModel {
    var interval: AutoClearInterval {
        didSet { defaults.set(interval.rawValue, forKey: Keys.interval) }
    }
    var limit: StorageLimit {
        didSet {
            defaults.set(limit.rawValue, forKey: Keys.limit)
            if limit.rawValue < oldValue.rawValue { Task { await runIfDue(.background, force: true) } }
        }
    }
    private(set) var usage: StorageUsage?
    private(set) var isCleaning = false
    private(set) var lastReport: MaintenanceReport?
    /// "Extinde indexul local": 0…1 while running.
    private(set) var expandProgress: Double?
    private(set) var expandStatus = ""

    @ObservationIgnored private let service: CacheMaintenanceService
    @ObservationIgnored private let store: ArticleStore?
    @ObservationIgnored private let archive: DateArchiveService
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var expandTask: Task<Void, Never>?
    @ObservationIgnored private var lastBackgroundCheck: Date?

    private enum Keys {
        static let interval = "autoClearInterval"
        static let limit = "maxStorageMB"
    }

    init(store: ArticleStore?, archive: DateArchiveService) {
        self.store = store
        self.archive = archive
        defaults.register(defaults: [Keys.interval: AutoClearInterval.every3Days.rawValue, Keys.limit: StorageLimit.mb60.rawValue])
        interval = AutoClearInterval(rawValue: defaults.string(forKey: Keys.interval) ?? "") ?? .every3Days
        limit = StorageLimit(rawValue: defaults.integer(forKey: Keys.limit)) ?? .mb60
        service = CacheMaintenanceService(
            store: store,
            images: CacheLayer(
                bytes: { await ImagePipeline.shared.diskBytes() },
                trim: { maxBytes, now in await ImagePipeline.shared.trimDisk(maxBytes: maxBytes, now: now) },
                clear: { await ImagePipeline.shared.clearAll() }
            ),
            http: CacheLayer(
                bytes: { URLCache.shared.currentDiskUsage },
                trim: { _, _ in 0 },
                clear: { URLCache.shared.removeAllCachedResponses() }
            ),
            web: CacheLayer(
                bytes: { StorageModel.webKitDiskBytes() },
                trim: { _, _ in 0 },
                clear: { await StorageModel.clearWebKitCaches() }
            ),
            cacheRoot: URL.cachesDirectory.appending(path: "StiriRO", directoryHint: .isDirectory),
            keepInCacheRoot: CacheMaintenanceService.keptFolders
        )
    }

    // MARK: Usage

    func refreshUsage() async {
        usage = await service.usage()
    }

    // MARK: Automatic triggers

    /// Launch: deferred 5 s on a low-priority task so startup stays instant.
    func scheduleLaunchCheck() {
        Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            await self?.runIfDue(.launch)
        }
    }

    /// App hidden / resigned active. Cheap when nothing is due; at most one check per 30 min.
    func appWentToBackground() {
        if let last = lastBackgroundCheck, Date.now.timeIntervalSince(last) < 30 * 60 { return }
        lastBackgroundCheck = .now
        Task.detached(priority: .utility) { [weak self] in
            await self?.runIfDue(.background)
        }
    }

    /// Quitting: runs a due cleanup within `limit`, then lets the app terminate.
    func runBeforeTermination(limit: Duration = .seconds(3)) async {
        _ = await withTimeout(limit) { [weak self] in
            await self?.runIfDue(.background)
        }
    }

    func runIfDue(_ trigger: CacheMaintenancePolicy.Trigger, force: Bool = false) async {
        guard !isCleaning else { return }
        isCleaning = true
        defer { isCleaning = false }
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        if let report = await service.runIfDue(trigger: force ? .manual : trigger, interval: interval, limit: limit,
                                               lowPowerMode: lowPower) {
            lastReport = report
            if usage != nil { usage = await service.usage() }
        }
    }

    // MARK: Manual actions

    /// "Curăță cache-ul acum": images, HTTP/WebKit, old unsaved bodies, vacuum. Saved stories and
    /// indexed titles stay.
    func cleanNow() async {
        guard !isCleaning else { return }
        isCleaning = true
        defer { isCleaning = false }
        lastReport = await service.run(limit: limit, clearEverything: true)
        usage = await service.usage()
    }

    /// "Extinde indexul local (ultimele pagini)": on demand only. Walks the outlets' day
    /// archives (sitemaps, WordPress date windows, Agerpres digests) back from today and indexes
    /// lightweight metadata, stopping at the database budget. Cancellable.
    func startExpandingIndex(days: Int = 7) {
        guard expandTask == nil, let store else { return }
        expandProgress = 0
        expandStatus = "Se pregătește…"
        let budget = limit.budget.databaseBytes
        expandTask = Task { [weak self, archive] in
            var added = 0
            var day = CalendarDay(containing: .now)
            for index in 0..<days {
                if Task.isCancelled { break }
                self?.expandStatus = "Ziua \(index + 1) din \(days): \(day.title)"
                let result = await archive.articles(on: day)
                if Task.isCancelled { break }
                await store.storeArchive(result.articles)
                added += result.articles.count
                self?.expandProgress = Double(index + 1) / Double(days)
                if await store.usedBytes() >= budget {
                    self?.expandStatus = "Oprit la limita de stocare · \(added) articole indexate"
                    break
                }
                day = day.adding(days: -1)
            }
            await store.enforceStorageCap(maxBytes: budget)
            guard let self else { return }
            if Task.isCancelled {
                self.expandStatus = "Anulat · \(added) articole indexate"
            } else if !self.expandStatus.hasPrefix("Oprit") {
                self.expandStatus = "Gata · \(added) articole indexate"
            }
            self.expandProgress = nil
            self.expandTask = nil
            self.usage = await self.service.usage()
        }
    }

    func cancelExpandingIndex() {
        expandTask?.cancel()
    }

    var isExpanding: Bool { expandProgress != nil }

    // MARK: WebKit

    /// WebKit's on-disk caches for this app (network cache, compiled content rules, offline data).
    nonisolated static func webKitDiskBytes() -> Int {
        let identifier = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        let library = URL.libraryDirectory
        return [library.appending(path: "Caches/\(identifier)/WebKit"), library.appending(path: "WebKit/\(identifier)")]
            .reduce(0) { $0 + CacheDirectoryJanitor.recursiveBytes($1) }
    }

    /// Removes transient WebKit data (disk, memory and fetch caches) from the default
    /// store, unless a web page or video embed is open right now.
    static func clearWebKitCaches() async {
        guard WebActivity.activeCount == 0 else { return }
        let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache]
        await WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast)
    }
}
