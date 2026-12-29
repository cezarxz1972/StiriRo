import Foundation

/// "Curățare automată cache" in Settings › Stocare.
public enum AutoClearInterval: String, CaseIterable, Sendable, Identifiable, Codable {
    case daily, every3Days, weekly, manual
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .daily: "Zilnic"
        case .every3Days: "La 3 zile"
        case .weekly: "Săptămânal"
        case .manual: "Doar manual"
        }
    }

    /// nil = never on a schedule (the storage cap still applies).
    public var seconds: TimeInterval? {
        switch self {
        case .daily: 24 * 3600
        case .every3Days: 3 * 24 * 3600
        case .weekly: 7 * 24 * 3600
        case .manual: nil
        }
    }
}

/// "Limită maximă storage": everything NewsRo keeps on disk (database, images, web/HTTP caches).
public enum StorageLimit: Int, CaseIterable, Sendable, Identifiable, Codable {
    case mb40 = 40, mb60 = 60, mb100 = 100
    public var id: Int { rawValue }
    public var label: String { "\(rawValue) MB" }

    /// How the total is shared: the database gets 35 of 60 MB (the default), images at most
    /// 25 MB, and the HTTP cache a fixed 10 MB that counts inside the total.
    public var budget: StorageBudget {
        let total = rawValue * 1024 * 1024
        let database = rawValue * 35 / 60 * 1024 * 1024
        let images = min(25 * 1024 * 1024, total - database)
        return StorageBudget(totalBytes: total, databaseBytes: database, imageBytes: images)
    }
}

public struct StorageBudget: Sendable, Equatable {
    public var totalBytes: Int
    public var databaseBytes: Int
    public var imageBytes: Int
    /// Thumbnails not used for 3 days are deleted.
    public static let imageTTL: TimeInterval = 3 * 24 * 3600
    /// `URLCache.shared` ceilings.
    public static let httpMemoryBytes = 4 * 1024 * 1024
    public static let httpDiskBytes = 10 * 1024 * 1024
}

/// When an automatic cleanup runs. Never on a timer: only piggybacked on launch (deferred) and
/// on the app going to the background or quitting, so there are no wakeups and no idle drain.
public enum CacheMaintenancePolicy {
    public enum Trigger: Sendable {
        case launch
        case background
        case manual
    }

    public static func shouldRun(trigger: Trigger, interval: AutoClearInterval, lastRun: Date?, now: Date,
                                 usageBytes: Int, capBytes: Int, lowPowerMode: Bool) -> Bool {
        if trigger == .manual { return true }
        let overCap = usageBytes > capBytes
        // Low Power Mode: an invisible background pass only runs in an emergency (well over the
        // cap). Launch cleanups happen while the user is on the app and are never held back.
        if lowPowerMode && trigger == .background && Double(usageBytes) <= Double(capBytes) * 1.2 { return false }
        if overCap { return true }
        guard let seconds = interval.seconds else { return false }
        guard let lastRun else { return true }
        return now.timeIntervalSince(lastRun) >= seconds
    }
}

/// Storage breakdown for Settings › Stocare.
public struct StorageUsage: Sendable, Equatable {
    public var databaseBytes = 0
    public var index = IndexStats()
    public var imageBytes = 0
    public var webBytes = 0
    public var lastCleanup: Date?

    public init() {}

    public var totalBytes: Int { databaseBytes + imageBytes + webBytes }
}

public struct MaintenanceReport: Sendable, Equatable {
    public var ranAt: Date
    public var imagesRemoved = 0
    public var bodiesStripped = 0
    public var rowsDeleted = 0
    public var staleFilesRemoved = 0
    public var bytesBefore = 0
    public var bytesAfter = 0
}

/// One cache layer outside the database (images, HTTP, WebKit), as closures so the app can plug
/// in ImageIO / WebKit pieces while the logic stays testable on any platform.
public struct CacheLayer: Sendable {
    public var bytes: @Sendable () async -> Int
    /// Evicts down to `maxBytes` (and by TTL where the layer has one).
    public var trim: @Sendable (_ maxBytes: Int, _ now: Date) async -> Int
    /// Empties the layer entirely (manual "Curăță cache-ul acum").
    public var clear: @Sendable () async -> Void

    public init(bytes: @escaping @Sendable () async -> Int,
                trim: @escaping @Sendable (_ maxBytes: Int, _ now: Date) async -> Int,
                clear: @escaping @Sendable () async -> Void) {
        self.bytes = bytes
        self.trim = trim
        self.clear = clear
    }

    public static let none = CacheLayer(bytes: { 0 }, trim: { _, _ in 0 }, clear: {})

    /// A plain directory of cache files with LRU + TTL eviction.
    public static func directory(_ url: URL, ttl: TimeInterval?) -> CacheLayer {
        CacheLayer(
            bytes: { CacheDirectoryJanitor.totalBytes(url) },
            trim: { maxBytes, now in CacheDirectoryJanitor.evict(url, maxBytes: maxBytes, ttl: ttl, now: now).filesRemoved },
            clear: {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            }
        )
    }
}

/// Keeps NewsRo's disk footprint bounded: image thumbnails (25 MB, 3-day TTL), HTTP and WebKit
/// caches, the search database (cap, rolling unsaved bodies, WAL truncation, incremental vacuum)
/// and stale temporary files. Saved stories, alert rules and settings are never deleted.
public actor CacheMaintenanceService {
    public static let lastRunKey = "lastCacheCleanupAt"
    /// What the archives keep in Caches/StiriRO; each folder limits its own size.
    static let archiveFolders = ["Sitemaps", "Pages"]
    /// Folders a clean-up leaves where they are.
    public static let keptFolders = Set(["Images"] + archiveFolders)

    private let store: ArticleStore?
    private let images: CacheLayer
    private let http: CacheLayer
    private let web: CacheLayer
    private let cacheRoot: URL?
    private let keepInCacheRoot: Set<String>
    private var isRunning = false

    public init(store: ArticleStore?, images: CacheLayer = .none, http: CacheLayer = .none, web: CacheLayer = .none,
                cacheRoot: URL? = nil, keepInCacheRoot: Set<String> = CacheMaintenanceService.keptFolders) {
        self.store = store
        self.images = images
        self.http = http
        self.web = web
        self.cacheRoot = cacheRoot
        self.keepInCacheRoot = keepInCacheRoot
    }

    public func usage() async -> StorageUsage {
        var usage = StorageUsage()
        if let store {
            usage.index = await store.indexStats()
            usage.databaseBytes = usage.index.fileBytes
            usage.lastCleanup = await store.metaDate(Self.lastRunKey)
        }
        usage.imageBytes = await images.bytes()
        usage.webBytes = await http.bytes() + web.bytes()
        return usage
    }

    /// Runs a cleanup only when the policy says it is due. Returns nil when skipped.
    public func runIfDue(trigger: CacheMaintenancePolicy.Trigger, interval: AutoClearInterval, limit: StorageLimit,
                         lowPowerMode: Bool, now: Date = .now) async -> MaintenanceReport? {
        guard !isRunning else { return nil }
        let usage = await usage()
        guard CacheMaintenancePolicy.shouldRun(trigger: trigger, interval: interval, lastRun: usage.lastCleanup, now: now,
                                               usageBytes: usage.totalBytes, capBytes: limit.budget.totalBytes,
                                               lowPowerMode: lowPowerMode) else { return nil }
        return await run(limit: limit, clearEverything: false, now: now)
    }

    /// One cleanup pass. `clearEverything` (manual button) empties the image, HTTP and web
    /// caches outright; the periodic pass only trims them to their budgets.
    @discardableResult
    public func run(limit: StorageLimit, clearEverything: Bool, now: Date = .now) async -> MaintenanceReport {
        isRunning = true
        defer { isRunning = false }
        let budget = limit.budget
        var report = MaintenanceReport(ranAt: now)
        report.bytesBefore = await usage().totalBytes

        if clearEverything {
            await images.clear()
            await http.clear()
            await web.clear()
            // Past months and lists of the archives: downloaded again when a search needs them.
            for folder in Self.archiveFolders {
                for file in cacheRoot.flatMap({ try? FileManager.default.contentsOfDirectory(at: $0.appending(path: folder), includingPropertiesForKeys: nil) }) ?? [] {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        } else {
            report.imagesRemoved = await images.trim(budget.imageBytes, now)
            // Transient HTTP / WebKit data is worth nothing between sessions.
            await http.clear()
            await web.clear()
        }

        if let store {
            report.bodiesStripped = await store.pruneBodies(now: now)
            await store.prune(now: now)
            let cap = await store.enforceStorageCap(maxBytes: budget.databaseBytes, now: now)
            report.bodiesStripped += cap.bodiesStripped
            report.rowsDeleted = cap.rowsDeleted
            await store.setMetaDate(now, for: Self.lastRunKey)
            // Last write of the pass, so the WAL is folded back and truncated to zero.
            await store.compact()
        }

        if let cacheRoot {
            report.staleFilesRemoved = CacheDirectoryJanitor.removeStale(in: cacheRoot, keeping: keepInCacheRoot,
                                                                          olderThan: 24 * 3600, now: now).filesRemoved
        }
        report.bytesAfter = await usage().totalBytes
        return report
    }
}
