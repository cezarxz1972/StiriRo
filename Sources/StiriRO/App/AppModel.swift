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
            if oldValue != selection { path.removeAll() }
        }
    }
    var path: [Article] = []
    var searchText = ""
    private(set) var searchResults: [RankedStory] = []

    // MARK: Feed state

    private(set) var stories: [RankedStory] = []
    private(set) var visibleStories: [RankedStory] = []
    private(set) var today = TodayLayout()
    private(set) var isRefreshing = false
    private(set) var lastRefresh: Date?
    private(set) var sourceStatus: [NewsSource: SourceStatus] = [:]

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

        defaults.register(defaults: [
            Keys.refreshInterval: RefreshInterval.thirty.rawValue,
            Keys.hideNoise: true,
            Keys.readerFontScale: 1.0,
        ])
        refreshInterval = RefreshInterval(rawValue: defaults.integer(forKey: Keys.refreshInterval)) ?? .thirty
        hideNoise = defaults.bool(forKey: Keys.hideNoise)
        readerFontScale = min(max(defaults.double(forKey: Keys.readerFontScale), 0.8), 1.6)
        enabledSources = Self.loadEnabledSources(from: defaults)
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
    }

    /// Fetches all outlets concurrently; failures fall back to the local cache without alerts.
    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let cachedBySource = Dictionary(grouping: cachedArticles, by: \.source)
        let storedValidators = await store?.validators() ?? [:]
        // Only send conditional headers when a 304 can be served from local cache.
        let validators = storedValidators.filter { cachedBySource[$0.key]?.isEmpty == false }

        let snapshot = await feedService.refresh(validators: validators)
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
        cachedArticles = merged
        lastRefresh = .now

        if let store {
            await store.upsert(fresh)
            await store.storeValidators(newValidators)
        }
        await rerank()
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
        updateSearch()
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

    /// Instant local filtering across title, summary and source name (diacritic-insensitive).
    func updateSearch() {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            searchResults = []
            return
        }
        searchResults = visibleStories.filter { story in
            story.allArticles.contains { article in
                article.title.localizedStandardContains(query)
                    || article.summary.localizedStandardContains(query)
                    || article.source.displayName.localizedStandardContains(query)
            }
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
