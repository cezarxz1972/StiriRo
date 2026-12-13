import AppKit
import Observation
import StiriCore
import SwiftUI

/// App-wide state: feeds, ranking, library, navigation and settings.
@Observable
@MainActor
final class AppModel {
    // MARK: Navigation

    var selection: SidebarItem? = .today {
        didSet {
            guard oldValue != selection else { return }
            path.removeAll()
            latestSelectionChanged()
        }
    }
    var path: [Article] = [] {
        didSet {
            // Remote archive hits opened from search are kept locally (searchable offline later).
            if let opened = path.last, opened != oldValue.last, search.isActive {
                Task { [store] in await store?.storeArchive([opened]) }
            }
        }
    }
    var searchText = "" {
        didSet { if searchText != oldValue { search.update(text: searchText) } }
    }
    /// All-time archive search (local instantly, then all six outlets' archives).
    let search: SearchModel

    // MARK: Feed state

    private(set) var stories: [RankedStory] = []
    private(set) var visibleStories: [RankedStory] = []
    private(set) var today = TodayLayout()
    private(set) var isRefreshing = false
    private(set) var lastRefresh: Date?
    private(set) var sourceStatus: [NewsSource: SourceStatus] = [:]
    /// Short confirmation after a manual refresh ("+4 știri noi", "Ești la zi · 01:45:12").
    private(set) var refreshPill: String?
    @ObservationIgnored private var pillTask: Task<Void, Never>?

    // MARK: Latest wire

    private(set) var wire: [WireItem] = []
    private(set) var wireRefreshedAt: Date?
    private(set) var isRefreshingWire = false
    /// Outlets that finished during the current Latest refresh (per-source progress).
    private(set) var wireCompleted: Set<NewsSource> = []
    private(set) var wireFailed: Set<NewsSource> = []
    /// New wire items since the user last looked at Latest (sidebar badge).
    private(set) var latestUnread = 0
    var latestSourceFilter: NewsSource?
    var latestAutoRefresh = false {
        didSet { scheduleLatestAutoRefresh() }
    }
    @ObservationIgnored private var latestAutoTask: Task<Void, Never>?
    private let wireService = LatestWireService()

    // MARK: Authors

    /// Bylines found by background enrichment or the reader, keyed by article id.
    private(set) var authorOverrides: [String: String] = [:]
    @ObservationIgnored private var enrichmentTask: Task<Void, Never>?
    private let enrichment: AuthorEnrichmentService

    // MARK: Library

    private(set) var saved: [LibraryEntry] = []
    private(set) var history: [LibraryEntry] = []
    private(set) var savedIDs: Set<String> = []

    // MARK: Settings (persisted)

    var refreshInterval: RefreshInterval {
        didSet {
            defaults.set(refreshInterval.rawValue, forKey: Keys.refreshInterval)
            scheduleAutoRefresh()
        }
    }
    var hideNoise: Bool {
        didSet {
            defaults.set(hideNoise, forKey: Keys.hideNoise)
            applyFilters()
        }
    }
    var enabledSources: Set<NewsSource> {
        didSet {
            // Stored as the disabled set so sources added in later versions start enabled.
            let disabled = Set(NewsSource.allCases).subtracting(enabledSources)
            defaults.set(disabled.map(\.rawValue), forKey: Keys.disabledSources)
            applyFilters()
        }
    }
    var readerFontScale: Double {
        didSet { defaults.set(readerFontScale, forKey: Keys.readerFontScale) }
    }

    // MARK: Services

    let store: ArticleStore?
    let contentService: ArticleContentService
    private let feedService = FeedService()
    private let rankingService = RankingService()
    private let defaults = UserDefaults.standard
    private var cachedArticles: [Article] = []
    private var homepageSlugs: [NewsSource: [String]] = [:]
    private var autoRefreshTask: Task<Void, Never>?
    private var started = false

    private enum Keys {
        static let refreshInterval = "refreshInterval"
        static let hideNoise = "hideNoise"
        static let enabledSources = "enabledSources"
        static let disabledSources = "disabledSources"
        static let readerFontScale = "readerFontScale"
    }

    init() {
        let store = try? ArticleStore(fileURL: ArticleStore.defaultURL())
        self.store = store
        contentService = ArticleContentService(store: store)
        enrichment = AuthorEnrichmentService(store: store)
        search = SearchModel(store: store)

        defaults.register(defaults: [
            Keys.refreshInterval: RefreshInterval.thirty.rawValue,
            Keys.hideNoise: true,
            Keys.readerFontScale: 1.0,
        ])
        refreshInterval = RefreshInterval(rawValue: defaults.integer(forKey: Keys.refreshInterval)) ?? .thirty
        hideNoise = defaults.bool(forKey: Keys.hideNoise)
        readerFontScale = min(max(defaults.double(forKey: Keys.readerFontScale), 0.8), 1.6)
        enabledSources = Self.loadEnabledSources(from: defaults)
        search.fallbackArticles = { [weak self] in self?.cachedArticles ?? [] }
    }

    // MARK: Lifecycle

    /// Shows cached stories instantly, then refreshes from the network.
    func start() async {
        guard !started else { return }
        started = true
        if let store {
            await store.prune()
            cachedArticles = await store.cachedArticles()
            await reloadLibrary()
        }
        if !cachedArticles.isEmpty {
            await rerank()
        }
        await refresh()
        scheduleAutoRefresh()
        await refreshLatest()
    }

    /// Fetches all outlets concurrently; failures fall back to the local cache without alerts.
    /// - Parameter policy: `.forceRefresh` (⌘R / toolbar / "Actualizează acum") bypasses
    ///   URLCache and intermediaries and ignores stored ETags, so every outlet is fresh to the second.
    func refresh(policy: HTTPClient.FetchPolicy = .standard) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let cachedBySource = Dictionary(grouping: cachedArticles, by: \.source)
        let storedValidators = await store?.validators() ?? [:]
        // Only send conditional headers when a 304 can be served from local cache.
        let validators = storedValidators.filter { cachedBySource[$0.key]?.isEmpty == false }

        let snapshot = await feedService.refresh(validators: validators, policy: policy)
        var merged: [Article] = []
        var fresh: [Article] = []
        var newValidators = storedValidators

        for source in NewsSource.allCases {
            let cached = cachedBySource[source] ?? []
            switch snapshot.results[source] {
            case .fresh(let articles):
                fresh += articles
                let freshIDs = Set(articles.map(\.id))
                merged += articles + cached.filter { !freshIDs.contains($0.id) }
                sourceStatus[source] = .ok(articleCount: articles.count)
                if let value = snapshot.validators[source] { newValidators[source] = value }
            case .notModified:
                merged += cached
                sourceStatus[source] = .ok(articleCount: cached.count)
            case .failed(let message):
                merged += cached
                sourceStatus[source] = .offline(message: message, cachedCount: cached.count)
            case nil:
                merged += cached
            }
        }

        for (source, slugs) in snapshot.homepageSlugs {
            homepageSlugs[source] = slugs
        }
        // Keep bylines found earlier by enrichment (fresh feed items do not carry them).
        if let store { merged = await store.applyingAuthors(merged) }
        cachedArticles = merged
        lastRefresh = .now

        if let store {
            await store.upsert(fresh)
            await store.storeValidators(newValidators)
        }
        await rerank()
        scheduleEnrichment()
    }

    /// Manual refresh: feeds and the Latest wire together, then a brief result pill.
    func forceRefresh() async {
        let before = Set(cachedArticles.map(\.id)).union(wire.map(\.id))
        async let feeds: Void = refresh(policy: .forceRefresh)
        async let latest: Void = refreshLatest()
        _ = await (feeds, latest)
        let after = Set(cachedArticles.map(\.id)).union(wire.map(\.id))
        let added = before.isEmpty ? 0 : after.subtracting(before).count
        let time = Date.now.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits).locale(RomanianDate.locale))
        showPill(added > 0 ? "+\(added) \(added == 1 ? "știre nouă" : "știri noi")" : "Ești la zi · \(time)")
    }

    private func showPill(_ text: String) {
        refreshPill = text
        pillTask?.cancel()
        pillTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.refreshPill = nil
        }
    }

    // MARK: Latest

    /// Dual-layer fetch (RSS + listing pages) of all outlets, newest first to the second.
    func refreshLatest() async {
        guard !isRefreshingWire else { return }
        isRefreshingWire = true
        wireCompleted = []
        defer { isRefreshingWire = false }
        let snapshot = await wireService.refresh(sources: NewsSource.allCases) { [weak self] source, _ in
            await MainActor.run { _ = self?.wireCompleted.insert(source) }
        }
        guard !snapshot.items.isEmpty else {
            wireFailed = snapshot.failedSources
            return
        }
        let enriched = (await store?.applyingAuthors(snapshot.items.map(\.article))) ?? snapshot.items.map(\.article)
        let byID = Dictionary(enriched.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        wire = snapshot.items.map { item in
            var copy = item
            if let article = byID[item.id] { copy.article = article }
            return copy
        }
        wireFailed = snapshot.failedSources
        wireRefreshedAt = snapshot.refreshedAt
        // Badge: new items the user would actually see in Latest (enabled outlets, no noise).
        if selection != .latest {
            latestUnread += snapshot.items.count { item in
                item.isNew && enabledSources.contains(item.article.source) && (!hideNoise || !item.article.isNoise)
            }
        }
        scheduleEnrichment()
    }

    var visibleWire: [WireItem] {
        wire.filter { item in
            enabledSources.contains(item.article.source)
                && (latestSourceFilter == nil || item.article.source == latestSourceFilter)
                && (!hideNoise || !item.article.isNoise)
        }
    }

    private func latestSelectionChanged() {
        scheduleLatestAutoRefresh()
        guard selection == .latest else { return }
        latestUnread = 0
        // Catch up when opening Latest if the wire is more than a minute old.
        if wireRefreshedAt.map({ Date.now.timeIntervalSince($0) > 60 }) ?? true {
            Task { await refreshLatest() }
        }
    }

    /// Optional 60 s auto-refresh: only while Latest is shown, the window is visible and
    /// focused, and Low Power Mode is off. Cancels immediately otherwise.
    private func scheduleLatestAutoRefresh() {
        latestAutoTask?.cancel()
        latestAutoTask = nil
        guard latestAutoRefresh, selection == .latest else { return }
        latestAutoTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self else { return }
                guard self.selection == .latest, self.latestAutoRefresh else { return }
                if self.canRefreshInBackground, NSApp.isActive, NSApp.keyWindow != nil {
                    await self.refreshLatest()
                }
            }
        }
    }

    /// Live clocks (Latest ages) tick only while the app is active, its window visible and
    /// focused, and Low Power Mode is off.
    private(set) var clocksRunning = true

    /// Called when the app or window visibility changes: stop or resume the Latest timer,
    /// author enrichment and the live clocks.
    func appActivityChanged() {
        scheduleLatestAutoRefresh()
        if !canRefreshInBackground { enrichmentTask?.cancel() } else { scheduleEnrichment() }
        let running = canRefreshInBackground && NSApp.isActive && NSApp.keyWindow != nil
        if running != clocksRunning { clocksRunning = running }
    }

    // MARK: Author enrichment

    func author(for article: Article) -> String? {
        if let author = article.author, !AuthorNormalizer.isDesk(author) { return author }
        return authorOverrides[article.id] ?? article.author
    }

    /// Background byline lookup for items without one: Latest first, then Astăzi. Max three
    /// requests at a time; paused in Low Power Mode or while the window is hidden.
    private func scheduleEnrichment() {
        enrichmentTask?.cancel()
        guard canRefreshInBackground else { return }
        let prioritized = (wire.prefix(60).map(\.article) + visibleStories.prefix(60).map(\.lead))
            .filter { author(for: $0) == nil }
        guard !prioritized.isEmpty else { return }
        enrichmentTask = Task { [weak self, enrichment] in
            await enrichment.enrich(prioritized) { id, author in
                await MainActor.run { self?.authorOverrides[id] = author }
            }
        }
    }

    /// The reader extracted a byline: show it everywhere and persist it.
    func noteAuthor(_ author: String?, for article: Article) {
        guard let author = AuthorNormalizer.normalize(author) else { return }
        authorOverrides[article.id] = author
        Task { [enrichment] in await enrichment.record(author, for: article.id) }
    }

    private func rerank() async {
        // Rank the last 36 hours; fall back to everything cached when offline for long.
        let cutoff = Date.now.addingTimeInterval(-36 * 3600)
        var candidates = cachedArticles.filter { $0.publishedAt >= cutoff }
        if candidates.count < 30 { candidates = cachedArticles }
        stories = await rankingService.rank(articles: candidates, homepageSlugs: homepageSlugs)
        applyFilters()
    }

    private func applyFilters() {
        visibleStories = stories.filter { story in
            (!hideNoise || !story.isNoise) && enabledSources.contains(story.lead.source)
        }
        today = TodayLayout(stories: visibleStories)
    }

    // MARK: Auto refresh (battery aware)

    private func scheduleAutoRefresh() {
        autoRefreshTask?.cancel()
        guard let interval = refreshInterval.duration else { return }
        autoRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                if self.canRefreshInBackground {
                    await self.refresh()
                }
            }
        }
    }

    /// No polling while hidden, occluded, minimized or in Low Power Mode.
    var canRefreshInBackground: Bool {
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled, !NSApp.isHidden else { return false }
        return NSApp.windows.contains { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) }
    }

    /// Called when the window becomes visible again: catch up if a refresh was skipped.
    func windowBecameVisible() {
        appActivityChanged()
        guard let interval = refreshInterval.duration, canRefreshInBackground else { return }
        let seconds = Double(interval.components.seconds)
        if let lastRefresh, Date.now.timeIntervalSince(lastRefresh) < seconds { return }
        Task { await refresh() }
    }

    // MARK: Lists per destination

    func stories(for item: SidebarItem) -> [RankedStory] {
        switch item {
        case .today, .top:
            Array(visibleStories.prefix(60))
        case .latest:
            visibleWire.map { RankedStory(article: $0.article) }
        case .saved:
            saved.map { RankedStory(article: $0.article) }
        case .history:
            history.map { RankedStory(article: $0.article) }
        case .source(let source):
            visibleStories.filter { $0.allArticles.contains { $0.source == source } }
                .map { $0.focused(on: source) }
        case .category(let category):
            visibleStories.filter { $0.lead.category == category }
        }
    }

    // MARK: Reading & library

    func open(_ article: Article) {
        if path.last != article {
            path.append(article)
        }
        Task {
            await store?.recordRead(article)
            await reloadLibrary()
        }
    }

    func story(containing article: Article) -> RankedStory? {
        stories.first { story in story.allArticles.contains { $0.id == article.id } }
    }

    var currentArticle: Article? { path.last }

    func isSaved(_ article: Article) -> Bool { savedIDs.contains(article.id) }

    // MARK: Video

    /// Articles whose page was found to contain a video this session.
    private(set) var videoArticleIDs: Set<String> = []

    func hasVideo(_ article: Article) -> Bool {
        article.hasVideoHint || videoArticleIDs.contains(article.id)
    }

    func noteVideo(in article: Article) {
        videoArticleIDs.insert(article.id)
    }

    /// Reads the disabled-sources list; migrates the older "enabled" list, where a source missing
    /// from it was only "disabled" if it already existed when the list was written.
    private static func loadEnabledSources(from defaults: UserDefaults) -> Set<NewsSource> {
        let all = Set(NewsSource.allCases)
        if let disabled = defaults.stringArray(forKey: Keys.disabledSources) {
            return all.subtracting(disabled.compactMap(NewsSource.init(rawValue:)))
        }
        guard let legacy = defaults.stringArray(forKey: Keys.enabledSources) else { return all }
        let original: Set<NewsSource> = [.digi24, .protv, .observator]
        let enabled = Set(legacy.compactMap(NewsSource.init(rawValue:)))
        let disabled = original.subtracting(enabled)
        defaults.set(disabled.map(\.rawValue), forKey: Keys.disabledSources)
        defaults.removeObject(forKey: Keys.enabledSources)
        return all.subtracting(disabled)
    }

    func toggleSaved(_ article: Article) {
        let wasSaved = isSaved(article)
        if wasSaved { savedIDs.remove(article.id) } else { savedIDs.insert(article.id) }
        Task {
            if wasSaved {
                await store?.unsave(id: article.id)
            } else {
                await store?.save(article)
            }
            await reloadLibrary()
        }
    }

    func clearHistory() {
        Task {
            await store?.clearHistory()
            await reloadLibrary()
        }
    }

    private func reloadLibrary() async {
        guard let store else { return }
        saved = await store.savedEntries()
        history = await store.historyEntries()
        savedIDs = Set(saved.map(\.id))
    }

    func openInSafari(_ article: Article) {
        let safari = URL(fileURLWithPath: "/Applications/Safari.app")
        if FileManager.default.fileExists(atPath: safari.path(percentEncoded: false)) {
            NSWorkspace.shared.open([article.url], withApplicationAt: safari, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(article.url)
        }
    }

    func copyLink(_ article: Article) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(article.url.absoluteString, forType: .string)
    }

    // MARK: Reader font size

    func increaseFont() { readerFontScale = min(1.6, (readerFontScale + 0.1).rounded(toPlaces: 1)) }
    func decreaseFont() { readerFontScale = max(0.8, (readerFontScale - 0.1).rounded(toPlaces: 1)) }
    func resetFont() { readerFontScale = 1.0 }

    // MARK: Cache

    func clearCaches() async {
        await ImagePipeline.shared.clearAll()
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let factor = pow(10, Double(places))
        return (self * factor).rounded() / factor
    }
}
