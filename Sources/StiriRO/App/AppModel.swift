import AppKit
import Observation
import StiriCore
import SwiftUI
import UniformTypeIdentifiers

/// App-wide state: feeds, ranking, library, navigation and settings.
@Observable
@MainActor
final class AppModel {
    // MARK: Navigation

    var selection: SidebarItem? = .today {
        didSet {
            guard oldValue != selection else { return }
            if selection == .search { pageBeforeSearch = oldValue ?? .today }
            // An active search covers every page: picking another one leaves the search.
            if !searchText.isEmpty { searchText = "" }
            path.removeAll()
            // Open reader tabs stay (lightweight) and come back with the „Taburi" button.
            isWorkspaceVisible = false
            articleSelection.end()
            latestSelectionChanged()
            updateBriefingActivity()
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
        didSet {
            guard searchText != oldValue else { return }
            search.update(text: searchText)
            // Results show on the page under the reader: typing a new search leaves the article.
            if !searchText.isEmpty {
                isWorkspaceVisible = false
                if !path.isEmpty { path.removeAll() }
            }
            articleSelection.end()
            updateBriefingActivity()
        }
    }
    /// Multi-select for the „Revista presei" export (Search, Ediție pe dată, Salvate).
    let articleSelection = ArticleSelection()
    /// Sheet shown over the main window: ACTUALIZAT diff, story timeline, pressroom stats.
    var editorialSheet: EditorialSheet?
    /// All-time archive search (local instantly, then all six outlets' archives).
    let search: SearchModel
    /// "Căutare online": the local index and Google News (see AppModel+OnlineSearch).
    let onlineSearch: OnlineSearchModel
    /// "Arhivă 2008–2017" on that page, off at first (see AppModel+PressArchive).
    let pressArchive = PressArchiveModel(keyFile: .standard)
    /// Bumped by ⌘F; the Reader on top of the stack opens its find bar.
    private(set) var findRequest = 0
    /// ⌘F: in the open article, or the app's search when no article is open.
    func requestFind() {
        if currentArticle == nil { requestSearch() } else { findRequest += 1 }
    }
    /// Bumped by ⌘K; the page "Caută" puts the cursor in its field.
    private(set) var searchRequest = 0
    func requestSearch() {
        showPage(.search)
        searchRequest += 1
    }
    /// Where Escape leads from the results of a search.
    @ObservationIgnored private var pageBeforeSearch: SidebarItem = .today

    /// A click in the sidebar: that page, also when a story covers it.
    func showPage(_ item: SidebarItem) {
        guard selection == item else { return selection = item }
        isWorkspaceVisible = false
        if !path.isEmpty { path.removeAll() }
    }

    /// Ends the search and goes back to the page it was started from.
    func leaveSearch() {
        searchText = ""
        if selection == .search { selection = pageBeforeSearch }
    }

    // MARK: Reader tabs (see AppModel+Tabs)

    /// In-window reader tabs (⌘Click, ⌘T, ⌘W, ⌃Tab, ⌘1…⌘8) and each tab's split pane.
    var tabs = ReaderTabManager<Article>()
    /// The tab workspace covers the feed (which stays alive underneath, scroll position kept).
    var isWorkspaceVisible = false
    /// Lightweight reader state (extracted text, scroll offset) of the articles open in tabs;
    /// no views, web views or players. Pruned whenever a tab closes.
    @ObservationIgnored var readerModels: [String: ReaderModel] = [:]
    /// The app's main windows (⌘W and Quick Look act only there), held weakly.
    @ObservationIgnored let mainWindows = NSHashTable<NSWindow>.weakObjects()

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

    var wire: [WireItem] = []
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

    // MARK: Source health

    /// Passive per-outlet health (feed, Latest, archive), refreshed after each real fetch.
    private(set) var sourceHealth: [SourceHealthReport] = []
    private(set) var isCheckingSources = false

    // MARK: Authors

    /// Bylines found by background enrichment, hydration or the reader, keyed by article id.
    /// Every card, row and the reader consult it (`author(for:)`), so a byline found anywhere
    /// shows everywhere at once: Astăzi, categories, sources, clusters, Latest, Saved, History,
    /// search and the date edition. Only the cards of the articles concerned are drawn again.
    private let authorOverrides = KeyedFacts<String>()
    /// Publication dates read from article pages (enrichment, hydration, Reader), keyed by id.
    /// A listing card that printed no date has an unknown date until one lands here.
    private let dateOverrides = KeyedFacts<VerifiedDate>()
    /// Pages read that print no publication date at all (the placeholder then gives way).
    private let undatedIDs = KeyedFacts<Bool>()
    /// Pictures the reader found on the article's own page where the card showed another (`picture(for:)`).
    private let pageImages = KeyedFacts<URL>()
    /// Stories known by their address alone whose page was read since (`current(_:)`).
    private let headlines = KeyedFacts<Article>()
    @ObservationIgnored private var enrichmentTask: Task<Void, Never>?
    @ObservationIgnored private var enrichmentGeneration = 0
    @ObservationIgnored private var visibleAuthorBuffer: [Article] = []
    @ObservationIgnored private var visibleAuthorTask: Task<Void, Never>?
    private let enrichment: AuthorEnrichmentService

    // MARK: Date edition

    /// "Ediție pe dată": any past day in the Astăzi layout (kept while reading an article).
    let dateEdition: DateEditionModel

    // MARK: Library

    private(set) var saved: [LibraryEntry] = []
    private(set) var history: [LibraryEntry] = []
    var savedIDs: Set<String> = []
    /// Articles marked read (persisted per canonical URL, newest `ArticleStore.readLimit`).
    private(set) var readIDs: Set<String> = [] {
        didSet { if quickFilters.hideRead && readIDs != oldValue { applyFilters() } }
    }

    // MARK: Smart folders (see AppModel+SmartFolders)

    /// „Dosare inteligente" in sidebar order.
    var smartFolders: [SmartFolder] = []
    /// Unread matches of the last 7 days per folder id (sidebar badges). Recomputed in SQLite only
    /// after a feed refresh or a read-state change: never on a timer.
    var smartFolderUnread: [String: Int] = [:]
    /// Bumped with every recount, so an open folder page reloads its rows.
    var smartFolderRevision = 0
    /// The folder being created or edited (sheet).
    var smartFolderDraft: SmartFolderDraft?
    @ObservationIgnored var smartFolderCountTask: Task<Void, Never>?

    // MARK: Entity dossiers (see AppModel+Entities)

    @ObservationIgnored var entityIndexTask: Task<Void, Never>?

    // MARK: Breaking acum / Subiectele zilei (see AppModel+Trends)

    /// Computed once per ranking pass, locally; nothing runs in between.
    var breakingSpikes: [BreakingSpike] = []
    var trendingTopics: [TrendingTopic] = []
    /// The „Subiectele zilei" pill filtering Astăzi, if any.
    var selectedTopic: TrendingTopic?
    /// Spikes closed with ✕ this session (by article id, so a new lead does not bring one back).
    var dismissedSpikeArticleIDs: Set<String> = []

    /// On-demand Wayback Machine lookups from the Reader (never automatic).
    let wayback = WaybackService()

    // MARK: Quick filters (Latest and Astăzi)

    var quickFilters = QuickFilters() {
        didSet {
            guard quickFilters != oldValue else { return }
            if quickFilters.hideClickbait != oldValue.hideClickbait { persist(.bool(quickFilters.hideClickbait), forKey: Keys.hideClickbait) }
            applyFilters()
            if quickFilters.hideClickbait != oldValue.hideClickbait { briefing.filtersChanged() }
        }
    }

    // MARK: Briefing (see AppModel+Briefing)

    /// Any day, time window and outlets; keeps the last few past days in memory.
    let briefing: BriefingModel

    // MARK: Alerts

    let notifications = NotificationService()
    /// Alert rules (persisted in SQLite); see `setAlertsEnabled` for the master switch.
    var alertSettings = AlertSettings() {
        didSet {
            guard alertSettings != oldValue else { return }
            let settings = alertSettings
            Task { [store] in await store?.storeAlertSettings(settings) }
            alertSettingsChanged()
        }
    }
    @ObservationIgnored private var alertCheckTask: Task<Void, Never>?
    @ObservationIgnored private var automaticTerminationDisabled = false
    /// Opens the main window again after it was closed (set by the window's view).
    @ObservationIgnored var openMainWindow: (() -> Void)?

    // MARK: Settings (persisted)

    var refreshInterval: RefreshInterval {
        didSet {
            persist(.number(Double(refreshInterval.rawValue)), forKey: Keys.refreshInterval)
            scheduleAutoRefresh()
            scheduleAlertChecks()
        }
    }
    var hideNoise: Bool {
        didSet {
            persist(.bool(hideNoise), forKey: Keys.hideNoise)
            applyFilters()
        }
    }
    var enabledSources: Set<NewsSource> {
        didSet {
            // Stored as the disabled set so sources added in later versions start enabled.
            let disabled = Set(NewsSource.allCases).subtracting(enabledSources)
            persist(.strings(disabled.map(\.rawValue).sorted()), forKey: Keys.disabledSources)
            applyFilters()
            briefing.filtersChanged()
        }
    }
    var readerFontScale: Double {
        didSet { persist(.number(readerFontScale), forKey: Keys.readerFontScale) }
    }

    // MARK: Custom RSS sources

    /// Settings › Surse RSS personalizate (definitions, logos, OPML).
    let customSources: CustomSourcesModel

    /// The six built-in outlets, then the enabled custom sources. Views iterate this instead of
    /// `NewsSource.allCases` so they re-render when a custom source is added, toggled or removed.
    var allSources: [NewsSource] {
        _ = customSources.sources
        return NewsSource.allCases
    }

    // MARK: Sync (see AppModel+Sync)

    /// Settings › Sincronizare & Backup.
    let sync: SyncModel
    /// Set while a sync's changes are applied: they are not changes made here.
    @ObservationIgnored var isApplyingSync = false

    // MARK: Services

    let store: ArticleStore?
    let contentService: ArticleContentService
    /// Disk usage, storage cap and automatic cache cleanup (Settings › Stocare).
    let storage: StorageModel
    /// Backup file export / import (Settings › Sincronizare & Backup).
    let backup = BackupModel()
    private let feedService: FeedService
    private let rankingService = RankingService()
    let defaults = UserDefaults.standard
    var cachedArticles: [Article] = []
    var homepageSlugs: [NewsSource: [String]] = [:]
    @ObservationIgnored private var autoRefreshTask: Task<Void, Never>?
    private var started = false

    // MARK: Idle state (single source of truth)

    /// True the moment nothing of NewsRo can be seen: every window minimized, hidden (⌘H),
    /// occluded (after a 1.5 s grace) or closed, or the Mac / its displays asleep. While idle no
    /// timer, poll, animation, enrichment, hydration, prefetch or media runs (App Nap friendly);
    /// only the optional background alert check (Settings › Alerte) may wake the app.
    private(set) var isAppIdle = false
    /// 3-state lifecycle: `.active` (frontmost, full speed), `.backgroundUnfocused` (window
    /// visible but another app in front: timers, sweeps and animations stop) and `.deepIdle`
    /// (= `isAppIdle`). macOS Low Power Mode never changes anything while `.active`; it only
    /// skips the optional invisible alert checks when the app is not active.
    private(set) var activity: ActivityState = .active
    @ObservationIgnored private var imageFlushTask: Task<Void, Never>?
    @ObservationIgnored private var memoryReliefTask: Task<Void, Never>?
    /// System / display sleep state (window state is sampled from AppKit on each event).
    @ObservationIgnored var visibility = AppVisibility()
    @ObservationIgnored private var idleDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var lastCatchUpAt: Date?
    @ObservationIgnored private var alertSchedule: BackgroundAlertSchedule?

    enum Keys {
        static let refreshInterval = "refreshInterval"
        static let hideNoise = "hideNoise"
        static let enabledSources = "enabledSources"
        static let disabledSources = "disabledSources"
        static let hideClickbait = "hideClickbait"
        static let readerFontScale = "readerFontScale"
        /// Read by the app delegate: keep running without a window for background alerts.
        static let keepRunningForAlerts = "keepRunningForAlerts"
    }

    /// Reads any day of the Știrile ProTV archive (Caută, Ediție pe dată, Briefing).
    let protvArchive: ProTVArchive
    let titleArchive: TitleArchive?
    var titleArchiveStatus = TitleArchiveStatus()
    @ObservationIgnored var titleTask: Task<Void, Never>?
    var isTitleArchiveOn = false {
        didSet {
            guard isTitleArchiveOn != oldValue else { return }
            defaults.set(isTitleArchiveOn, forKey: "titleArchiveOn")
            updateTitleArchive()
        }
    }

    let nameIndex: NameIndex?
    var nameIndexStatus = NameIndexStatus()
    @ObservationIgnored var indexTask: Task<Void, Never>?
    var isNameIndexOn = false {
        didSet {
            guard isNameIndexOn != oldValue else { return }
            defaults.set(isNameIndexOn, forKey: "nameIndexOn")
            updateNameIndexing()
        }
    }

    init() {
        let store = try? ArticleStore(fileURL: ArticleStore.defaultURL())
        self.store = store
        contentService = ArticleContentService(store: store)
        feedService = FeedService(validatorCache: HTTPValidatorCache(store: store))
        enrichment = AuthorEnrichmentService(store: store)
        // Long readings of an archive keep a modest pace, whatever they read.
        let paced = PacedFetcher()
        // Lists read once are kept for a while: going back to another year asks the site for nothing.
        let pages = PageCache(client: paced, directory: PageCache.defaultDirectory())
        let wayback = PageCache(client: WaybackCatalog.Client(), directory: PageCache.defaultDirectory())
        let recovery = ProTVRecovery(pages: paced) { try await wayback.data(from: $0) }
        // One archive reader for both pages, and one cache of past months for the search too, so
        // they share the sitemaps already downloaded.
        let sitemaps = SitemapDiskCache(directory: SitemapDiskCache.defaultDirectory(), client: PacedFetcher(client: HTTPClient(timeout: 20), interval: 0))
        let protvArchive = ProTVArchive(client: pages, store: store, sitemaps: sitemaps, recovery: recovery)
        let archive = DateArchiveService(sitemaps: sitemaps, store: store, protv: protvArchive)
        self.protvArchive = protvArchive
        // A story its site no longer has is read from the copy web.archive.org kept.
        dateEdition = DateEditionModel(store: store, archive: archive, hydrator: ArticleHydrator(pacer: paced, savedCopy: { try await wayback.data(from: $0) }))
        briefing = BriefingModel(store: store, archive: archive, hydrator: ArticleHydrator(pacer: paced, savedCopy: { try await wayback.data(from: $0) }))
        let namesFile = ArticleStore.defaultURL().deletingLastPathComponent().appending(path: "names.sqlite")
        nameIndex = try? NameIndex(fileURL: namesFile, client: PacedFetcher(burst: 4, urgency: .background))
        // Its own pace, without a quick start: it steps aside while the person searches.
        let titles = try? TitleArchive(fileURL: ArticleStore.defaultURL().deletingLastPathComponent().appending(path: "titles.sqlite"),
                                       client: PacedFetcher(client: HTTPClient(timeout: 30), burst: 1, urgency: .background))
        titleArchive = titles
        // One pace for every question to Google News, whoever asks.
        let news = NewsSearchService()
        search = SearchModel(store: store, names: nameIndex, titles: titles, service: ArchiveSearchService(client: pages, sitemaps: sitemaps, store: store, recovery: recovery, news: news, perSourceTimeout: .seconds(20)),
                             dateService: archive, hydrator: ArticleHydrator(client: HTTPClient(timeout: 10), maxConcurrent: 6, perArticleTimeout: .seconds(12), pacer: paced, pacesEverySite: true,
                                                                              savedCopy: { try await wayback.data(from: $0) }))
        onlineSearch = OnlineSearchModel(service: news) { query in
            let saved = await store?.searchIndex(query, limit: OnlineSearchModel.localLimit).map(\.article) ?? []
            let known = Set(saved.map(\.id))
            let titles = await titles?.search(query, limit: OnlineSearchModel.localLimit) ?? []
            return saved + titles.filter { !known.contains($0.id) }
        }
        storage = StorageModel(store: store, archive: archive)
        customSources = CustomSourcesModel(store: store)
        sync = SyncModel(store: store)

        defaults.register(defaults: [
            Keys.refreshInterval: RefreshInterval.thirty.rawValue,
            Keys.hideNoise: true,
            Keys.readerFontScale: 1.0,
        ])
        refreshInterval = RefreshInterval(rawValue: defaults.integer(forKey: Keys.refreshInterval)) ?? .thirty
        hideNoise = defaults.bool(forKey: Keys.hideNoise)
        isNameIndexOn = defaults.bool(forKey: "nameIndexOn")
        quickFilters = QuickFilters(hideClickbait: defaults.bool(forKey: Keys.hideClickbait))
        readerFontScale = min(max(defaults.double(forKey: Keys.readerFontScale), 0.8), 1.6)
        enabledSources = Self.loadEnabledSources(from: defaults)
        search.waitForRest = { await ScrollActivity.shared.rest() }
        search.fallbackArticles = { [weak self] in self?.cachedArticles ?? [] }
        dateEdition.onAuthorsFound = { [weak self] found in self?.applyAuthors(found) }
        dateEdition.onDatesFound = { [weak self] found in self?.applyDates(found) }
        dateEdition.onHeadlinesFound = { [weak self] found in self?.applyHeadlines(found) }
        briefing.onHeadlinesFound = { [weak self] found in self?.applyHeadlines(found) }
        briefing.feed = { [weak self] in self?.briefingFeed ?? BriefingModel.Feed() }
        briefing.onAuthorsFound = { [weak self] found in self?.applyAuthors(found) }
        briefing.onDatesFound = { [weak self] found in self?.applyDates(found) }
        search.onDatesFound = { [weak self] found in self?.applyDates(found) }
        search.onAuthorsFound = { [weak self] found in self?.applyAuthors(found) }
        // Installed before launch finishes, so a click that launched NewsRo is not lost.
        notifications.installDelegate()
        notifications.onOpenArticle = { [weak self] article in self?.openFromNotification(article) }
        notifications.onOpenSummary = { [weak self] in self?.openAlertSummary() }
        customSources.onChange = { [weak self] added, articles in self?.customSourcesChanged(added: added, articles: articles) }
        // A due cleanup runs (at most 3 s) before NewsRo quits.
        AppDelegate.beforeTerminate = { [weak self] in await self?.finishBeforeTermination() }
        updateNameIndexing()
        isTitleArchiveOn = defaults.bool(forKey: "titleArchiveOn")
        updateTitleArchive()
    }

    // MARK: Lifecycle

    /// Shows cached stories instantly, then refreshes from the network.
    func start() async {
        guard !started else { return }
        started = true
        // Custom sources are known before anything is decoded, ranked or fetched.
        await customSources.load()
        enabledSources = Self.loadEnabledSources(from: defaults)
        if let store {
            await store.prune()
            cachedArticles = await store.cachedArticles()
            readIDs = await store.readIDs()
            alertSettings = await store.alertSettings()
            await reloadLibrary()
            await loadSmartFolders()
        }
        // Periodic cache cleanup is checked 5 s after launch on a low-priority task.
        storage.scheduleLaunchCheck()
        await notifications.activate()
        alertSettingsChanged()
        if !cachedArticles.isEmpty {
            await rerank()
        }
        await refresh()
        scheduleAutoRefresh()
        await refreshLatest()
        await connectSync()
    }

    /// Quitting: a change still waiting to be synced is written, then a due cleanup runs, each
    /// within its own few seconds.
    private func finishBeforeTermination() async {
        // A race, not a task group: a folder that does not answer must not hold up quitting.
        let (finished, continuation) = AsyncStream<Void>.makeStream()
        Task { [sync] in
            await sync.flushPending()
            continuation.finish()
        }
        Task {
            try? await Task.sleep(for: .seconds(3))
            continuation.finish()
        }
        for await _ in finished {}
        await storage.runBeforeTermination()
    }

    /// Fetches all outlets concurrently; failures fall back to the local cache without alerts.
    /// - Parameter policy: `.forceRefresh` (⌘R / toolbar / "Actualizează acum") bypasses
    ///   URLCache and intermediaries and ignores stored ETags, so every outlet is fresh to the second.
    ///
    /// The work runs in a task of its own that nobody cancels: the timer, view or gesture that asked
    /// for it only waits. Losing focus or minimizing mid-refresh used to cancel the requests and
    /// leave every outlet marked offline; now a started refresh always completes (bounded by the
    /// request timeouts). Callers arriving meanwhile share it; ⌘R during an automatic pass waits
    /// for it, then runs a forced one.
    func refresh(policy: HTTPClient.FetchPolicy = .standard) async {
        while let running = refreshTask {
            let isEnough = policy != .forceRefresh || refreshTaskIsForced
            await running.value
            if isEnough { return }
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performRefresh(policy: policy)
            self.refreshTask = nil
        }
        refreshTask = task
        refreshTaskIsForced = policy == .forceRefresh
        await task.value
    }
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTaskIsForced = false

    private func performRefresh(policy: HTTPClient.FetchPolicy) async {
        isRefreshing = true
        defer { isRefreshing = false }
        if policy == .forceRefresh { await retryPictures() }

        let sourcesWithCache = Set(cachedArticles.map(\.source))
        // Only send conditional headers when a 304 can be served from local cache.
        let validators = (await store?.validators() ?? [:]).filter { sourcesWithCache.contains($0.key) }

        let snapshot = await feedService.refresh(validators: validators, policy: policy)
        var merged: [Article] = []
        var fresh: [Article] = []
        // Read after the network: bylines, dates and images found meanwhile are kept.
        let cachedBySource = Dictionary(grouping: cachedArticles, by: \.source)

        for source in NewsSource.allCases {
            let cached = cachedBySource[source] ?? []
            switch snapshot.results[source] {
            case .fresh(var articles):
                // A thumbnail recovered earlier from the page survives a feed that prints none, or another.
                let known = Dictionary(cached.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                articles = articles.map { article in known[article.id].map(article.keepingPicture) ?? article }
                fresh += articles
                let freshIDs = Set(articles.map(\.id))
                merged += articles + cached.filter { !freshIDs.contains($0.id) }
                sourceStatus[source] = .ok(articleCount: articles.count)
            case .notModified:
                merged += cached
                sourceStatus[source] = .ok(articleCount: cached.count)
            case .failed(let message):
                merged += cached
                sourceStatus[source] = .offline(message: message, cachedCount: cached.count)
            case .cancelled, nil:
                // No answer either way: the outlet keeps the state it had.
                merged += cached
            }
        }

        for (source, slugs) in snapshot.homepageSlugs {
            homepageSlugs[source] = slugs
        }
        if let store {
            // Record headline / summary edits on the same URL ("ACTUALIZAT"), then keep bylines
            // found earlier by enrichment (fresh feed items do not carry them).
            await store.trackRevisions(fresh)
            // A story keeps its first publication time when the outlet re-dates it.
            let settled = Dictionary(await store.settlingDates(fresh).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            merged = merged.map { settled[$0.id] ?? $0 }
            merged = await store.applyingRevisions(store.applyingAuthors(merged))
        }
        // The same window the database keeps: a week-long session holds no more than a fresh start.
        let freshIDs = Set(fresh.map(\.id)), oldest = Date.now.addingTimeInterval(-ArticleStore.retention)
        merged.removeAll { $0.publishedAt < oldest && !freshIDs.contains($0.id) }
        cachedArticles = merged
        lastRefresh = .now

        if let store {
            await store.upsert(fresh)
            await store.storeValidators(snapshot.validators)
        }
        await rerank()
        // New rows are in the index: folder badges are recounted once, in SQLite.
        refreshSmartFolderCounts()
        scheduleEnrichment()
        scheduleEntityIndexing()
        await reloadSourceHealth()
        await evaluateAlerts()
        scheduleMemoryRelief()
    }

    /// The Mac moved to another network: sites that refused the old one are asked again right away.
    func networkChanged() async {
        await SiteGate.shared.networkChanged()
        await connectionReturned()
    }

    /// Online again: pictures and outlets that failed meanwhile are asked once more, now or as soon
    /// as the person comes back to NewsRo.
    func connectionReturned() async {
        await retryPictures()
        search.connectionReturned()
        dateEdition.connectionReturned()
        briefing.connectionReturned()
        guard sourceStatus.values.contains(where: \.isOffline) || !wireFailed.isEmpty else { return }
        guard isBackgroundWorkAllowed else {
            mustRefreshOnReturn = true
            return
        }
        async let feeds: Void = refresh()
        async let latest: Void = refreshLatest()
        _ = await (feeds, latest)
    }

    /// Outlets were offline and the connection came back while NewsRo was not in front.
    @ObservationIgnored private var mustRefreshOnReturn = false

    /// Goes up when pictures that failed are worth asking for again.
    private(set) var pictureRetry = 0

    private func retryPictures() async {
        await ImagePipeline.shared.retryFailedImages()
        await ArticleImageResolver.shared.retryFailed()
        pictureRetry += 1
    }

    /// Headlines of the outlet's homepage the person has open in `SiteCheckSheet`. Returns how many.
    func importHomepage(_ html: String, source: NewsSource) async -> Int {
        // Never lands in the middle of a refresh, which would write back the older list.
        await refreshTask?.value
        var articles = await Task.detached { FeedService.articles(homepage: html, source: source) }.value
        guard !articles.isEmpty else { return 0 }
        if let store {
            await store.trackRevisions(articles)
            articles = await store.applyingRevisions(store.applyingAuthors(articles))
        }
        let ids = Set(articles.map(\.id))
        cachedArticles = articles + cachedArticles.filter { !ids.contains($0.id) }
        sourceStatus[source] = .ok(articleCount: articles.count)
        await store?.upsert(articles)
        await rerank()
        refreshSmartFolderCounts()
        return articles.count
    }

    /// Reads the passive health snapshots (no network).
    func reloadSourceHealth() async {
        sourceHealth = await SourceHealthTracker.shared.reports()
    }

    /// "Verifică toate sursele acum": one concurrent live pass over all outlets' feeds and
    /// Latest layers (the results also update the feed), then the table is refreshed.
    func checkAllSources() async {
        guard !isCheckingSources else { return }
        isCheckingSources = true
        defer { isCheckingSources = false }
        async let feeds: Void = refresh(policy: .forceRefresh)
        async let latest: Void = refreshLatest(policy: .forceRefresh)
        _ = await (feeds, latest)
        await reloadSourceHealth()
    }

    /// Manual refresh: feeds and the Latest wire together, then a brief result pill.
    func forceRefresh() async {
        let before = Set(cachedArticles.map(\.id)).union(wire.map(\.id))
        async let feeds: Void = refresh(policy: .forceRefresh)
        async let latest: Void = refreshLatest(policy: .forceRefresh)
        _ = await (feeds, latest)
        let after = Set(cachedArticles.map(\.id)).union(wire.map(\.id))
        let added = before.isEmpty ? 0 : after.subtracting(before).count
        let time = RomanianDate.clock(.now)
        showPill(added > 0 ? "+\(added) \(added == 1 ? "știre nouă" : "știri noi")" : "Ești la zi · \(time)")
    }

    func showPill(_ text: String) {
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
    /// Like `refresh`, the work runs in its own task, so stopping the auto-refresh timer (focus
    /// lost, another page opened) never cuts it short.
    func refreshLatest(policy: HTTPClient.FetchPolicy = .standard) async {
        while let running = wireTask {
            let isEnough = policy != .forceRefresh || wireTaskIsForced
            await running.value
            if isEnough { return }
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performLatestRefresh(policy: policy)
            self.wireTask = nil
        }
        wireTask = task
        wireTaskIsForced = policy == .forceRefresh
        await task.value
    }
    @ObservationIgnored private var wireTask: Task<Void, Never>?
    @ObservationIgnored private var wireTaskIsForced = false

    private func performLatestRefresh(policy: HTTPClient.FetchPolicy) async {
        isRefreshingWire = true
        wireCompleted = []
        defer { isRefreshingWire = false }
        let snapshot = await wireService.refresh(sources: NewsSource.allCases, policy: policy) { [weak self] source, _ in
            await MainActor.run { _ = self?.wireCompleted.insert(source) }
        }
        await reloadSourceHealth()
        guard !snapshot.items.isEmpty else {
            wireFailed = snapshot.failedSources
            return
        }
        var enriched = snapshot.items.map(\.article)
        if let store {
            enriched = await store.trackRevisions(store.settlingDates(store.applyingAuthors(enriched)))
        }
        // Dates read from article pages this session count too (the store may be unavailable).
        enriched = enriched.map { article in
            guard !article.hasVerifiedDate, let date = dateOverrides.peek(article.id) else { return article }
            return article.withVerifiedDate(date.date, precision: date.precision)
        }
        await ScrollActivity.shared.rest()
        wire = LatestWire.applying(Dictionary(enriched.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), to: snapshot.items)
        wireFailed = snapshot.failedSources
        wireRefreshedAt = snapshot.refreshedAt
        // Badge: new items the user would actually see in Latest (enabled outlets, no noise).
        if selection != .latest {
            latestUnread += snapshot.items.count { item in
                item.isNew && enabledSources.contains(item.article.source) && (!hideNoise || !item.article.isNoise)
            }
        }
        scheduleEnrichment()
        // Rows that stay on screen through a refresh do not appear again: ask for the first ones here.
        if selection == .latest { checkEdits(visibleWire.prefix(12).map(\.article)) }
        await evaluateAlerts()
        scheduleMemoryRelief()
    }

    /// Latest rows on screen: when did the outlet last edit them? Read from the article page for
    /// the outlets whose feed does not say, at most once in 15 minutes each.
    func checkEdits(_ articles: [Article]) {
        guard isBackgroundWorkAllowed else { return }
        let due = articles.filter { AuthorEnrichmentService.printsEditsOnlyOnPage($0.source) }
        guard !due.isEmpty else { return }
        Task { [weak self, enrichment] in
            // Reading pages again can wait until the list stands still.
            await ScrollActivity.shared.rest()
            if await enrichment.enqueueEditCheck(due) > 0 { self?.runEnrichment() }
        }
    }

    var visibleWire: [WireItem] {
        let filters = quickFilters
        return wire.filter { item in
            enabledSources.contains(item.article.source)
                && (latestSourceFilter == nil || item.article.source == latestSourceFilter)
                && (!hideNoise || !item.article.isNoise)
                && (!filters.isActive || filters.allows(item.article, isRead: readIDs.contains(item.article.id)))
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

    /// Optional 60 s auto-refresh: exists only while Latest is shown and auto-refresh is on, the
    /// app is focused and not idle, and Low Power Mode is off. Otherwise there is no timer at all
    /// (never one that fires and returns early).
    private func scheduleLatestAutoRefresh() {
        let wanted = latestAutoRefresh && selection == .latest && isBackgroundWorkAllowed
        guard wanted != (latestAutoTask != nil) else { return }
        latestAutoTask?.cancel()
        latestAutoTask = nil
        guard wanted else { return }
        latestAutoTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60), tolerance: .seconds(5))
                guard !Task.isCancelled, let self else { return }
                await self.refreshLatest()
            }
        }
    }

    /// Live clocks (Latest ages) tick only while the app is active, its window visible and
    /// focused.
    private(set) var clocksRunning = true

    /// Focus / key-window changes (not visibility): Latest auto-refresh and the live clocks.
    func appActivityChanged() {
        applyActivityState()
    }

    // MARK: Idle controller

    /// Rotating refresh symbols and other repeating effects (not Reduce Motion: views add that).
    var allowsContinuousAnimation: Bool { Motion.allowsContinuous(reduceMotion: false, activity: activity) }

    /// Timers, enrichment sweeps and prefetches run only while the app is frontmost and visible.
    var isBackgroundWorkAllowed: Bool { ActivityPolicy.allowsBackgroundWork(activity) }

    /// A window, app or system visibility event. Minimize, hide, close and sleep go idle at once;
    /// occlusion goes idle after a 1.5 s grace (quick Mission Control / Space switches); every
    /// return to visible is immediate.
    func visibilityChanged(_ trigger: IdleTrigger) {
        switch trigger {
        case .systemWillSleep:
            visibility.isSystemAsleep = true
            // Requests would only fail: archives being read stop here and go on after waking up.
            search.suspend()
            dateEdition.suspend()
        case .systemDidWake:
            visibility.isSystemAsleep = false
            search.resume()
            dateEdition.resume()
        case .displaysDidSleep: visibility.areDisplaysAsleep = true
        case .displaysDidWake: visibility.areDisplaysAsleep = false
        default: break
        }
        let becomesIdle = sampleVisibility().isIdle
        idleDebounceTask?.cancel()
        idleDebounceTask = nil
        if let delay = IdleDebounce.delay(currentlyIdle: isAppIdle, becomesIdle: becomesIdle, trigger: trigger) {
            // One-shot grace period, re-sampled before it applies.
            idleDebounceTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self else { return }
                self.idleDebounceTask = nil
                if self.sampleVisibility().isIdle { self.setIdle(true) }
            }
            applyActivityState()
            return
        }
        setIdle(becomesIdle)
    }

    /// Window state straight from AppKit; panels and helper windows (tooltips, menus, popovers)
    /// never count as "visible".
    private func sampleVisibility() -> AppVisibility {
        var sample = visibility
        sample.isHidden = NSApp.isHidden
        sample.visibleWindowCount = NSApp.windows.count { window in
            // A video in full screen has a window of its own, on its own Space.
            window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
                && !(window is NSPanel) && (window.canBecomeMain || window.canBecomeKey && window.frame.contains(window.screen?.frame ?? .infinite))
        }
        return sample
    }

    private func setIdle(_ idle: Bool) {
        guard idle != isAppIdle else {
            applyActivityState()
            return
        }
        isAppIdle = idle
        if idle { enterIdle() } else { exitIdle() }
    }

    /// Everything nobody asked for stops: timers are cancelled (not paused), so are the pages that
    /// only complete what is shown; media pauses, decoded images leave RAM. A refresh, a search or a
    /// day being read goes on to its end, which is never far (`LongReading` keeps App Nap away).
    private func enterIdle() {
        cancelAutoRefresh()
        pillTask?.cancel()
        pillTask = nil
        refreshPill = nil
        search.windowsHidden()
        dateEdition.windowsHidden()
        briefing.releaseMemory()
        Task { [protvArchive] in await protvArchive.releaseMemory() }
        MediaIdleController.shared.suspend()
        Task.detached(priority: .utility) {
            await ImagePipeline.shared.cancelInFlightLoads()
            await ImagePipeline.shared.clearMemoryCache()
            MemoryRelief.releaseFreedPages()
        }
        // A due cache cleanup runs at most once per interval, as one quick .utility pass.
        storage.appWentToBackground()
        applyActivityState()
    }

    /// Back on screen: one catch-up refresh if the interval really elapsed (with a cooldown),
    /// the auto-refresh timer re-armed for the rest of its interval, paused work resumed.
    private func exitIdle() {
        MediaIdleController.shared.resume()
        search.windowsShown()
        dateEdition.windowsShown()
        // The catch-up refresh runs from `applyActivityState` once the app is `.active` again.
        applyActivityState()
    }

    /// Back to `.active` from `.backgroundUnfocused` or `.deepIdle`: one catch-up refresh only if
    /// the configured interval really elapsed (never on a quick ⌘Tab), the auto-refresh timer
    /// re-armed for the rest of its interval.
    private func catchUpAfterResume() {
        let policy = catchUpPolicy
        if started, mustRefreshOnReturn || policy.isRefreshDue(lastRefreshAt: lastRefresh, lastCatchUpAt: lastCatchUpAt) {
            mustRefreshOnReturn = false
            lastCatchUpAt = .now
            Task { [weak self] in await self?.refresh() }
            scheduleAutoRefresh(firstDelay: policy.interval)
        } else {
            let remaining = policy.nextFireDelay(lastRefreshAt: lastRefresh)
            scheduleAutoRefresh(firstDelay: remaining.map { max($0, policy.cooldown) })
        }
        if started, selection == .latest, latestAutoRefresh,
           wireRefreshedAt.map({ Date.now.timeIntervalSince($0) > 60 }) ?? true {
            Task { [weak self] in await self?.refreshLatest() }
        }
    }

    private var catchUpPolicy: RefreshCatchUpPolicy {
        RefreshCatchUpPolicy(interval: refreshInterval.duration.map { Double($0.components.seconds) })
    }

    /// Brings every background activity in line with (idle, Low Power Mode, focus). Idempotent:
    /// running timers are left alone, so focus changes never restart them.
    private func applyActivityState() {
        let previous = activity
        let new = ActivityPolicy.state(isIdle: isAppIdle, isFrontmost: NSApp.isActive)
        if new != previous {
            activity = new
            scheduleImageFlush(for: new)
            updateTitleArchive()
            updateNameIndexing()
        }
        if isBackgroundWorkAllowed {
            // Restarted only after a pause; new work (refresh, cards on screen) starts it itself.
            if enrichmentPaused { runEnrichment() }
            if started, new != previous { scheduleEntityIndexing() }
            if autoRefreshTask == nil { scheduleAutoRefresh() }
        } else {
            pauseEnrichment()
            cancelEntityIndexing()
            // Written now instead of leaving its countdown running in the background.
            Task { [weak self] in await self?.sync.flushPending() }
            cancelAutoRefresh()
        }
        scheduleLatestAutoRefresh()
        updateBriefingActivity()
        scheduleAlertChecks()
        let running = isBackgroundWorkAllowed && NSApp.keyWindow != nil
        if running != clocksRunning { clocksRunning = running }
        if ActivityPolicy.isCatchUpTransition(from: previous, to: new) { catchUpAfterResume() }
    }

    /// One cancellable task, no loop: flushes decoded images once (25 s after losing focus so a
    /// quick ⌘Tab back is instant, at once in deep idle) and exits. Returning to `.active`
    /// cancels it.
    private func scheduleImageFlush(for state: ActivityState) {
        imageFlushTask?.cancel()
        imageFlushTask = nil
        guard let delay = ActivityPolicy.imageFlushDelay(state), state != .deepIdle else { return }
        imageFlushTask = Task { [weak self] in
            try? await Task.sleep(for: delay, tolerance: .seconds(5))
            guard !Task.isCancelled else { return }
            await ImagePipeline.shared.clearMemoryCache()
            self?.imageFlushTask = nil
            self?.scheduleMemoryRelief()
        }
    }

    /// Gives the memory freed by a burst of work back to macOS: one short pass a few seconds after
    /// the first call. Calls made meanwhile share it, so a long burst is trimmed while it runs.
    private func scheduleMemoryRelief() {
        guard memoryReliefTask == nil else { return }
        memoryReliefTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4), tolerance: .seconds(1))
            // Trimming locks the allocator for a moment: never while a page moves.
            await ScrollActivity.shared.rest()
            await Task.detached(priority: .utility) { _ = MemoryRelief.releaseFreedPages() }.value
            self?.memoryReliefTask = nil
        }
    }

    // MARK: Author enrichment

    /// The best byline known for an article: a named journalist beats initials and a desk.
    func author(for article: Article) -> String? {
        guard let override = authorOverrides[article.id] else { return article.author }
        guard let own = article.author else { return override }
        return AuthorNormalizer.best([own, override])
    }

    /// The verified publication date of an article (its own, or one read from its page since),
    /// or nil while it is unknown: never shown as "chiar acum".
    func publishedDate(for article: Article) -> VerifiedDate? {
        if let override = dateOverrides[article.id], override.precision >= article.effectiveDatePrecision || !article.hasVerifiedDate {
            return override
        }
        return article.hasVerifiedDate ? VerifiedDate(date: article.publishedAt, precision: article.effectiveDatePrecision) : nil
    }

    /// When the outlet last edited the article, by the freshest copy known here.
    func outletEdit(for article: Article) -> Date? {
        let latest = wire.first { $0.id == article.id }?.article.outletUpdatedAt
        return article.withOutletUpdate(latest).outletEdit
    }

    /// No journalist named yet for this card (none, desk or initials only), or no real date.
    private func needsAuthor(_ article: Article) -> Bool {
        AuthorEnrichmentService.needsAuthor(article.withAuthor(authorOverrides.peek(article.id)))
            || (!article.hasVerifiedDate && dateOverrides.peek(article.id) == nil && undatedIDs.peek(article.id) == nil)
            || (article.isPlaceholderTitle && headlines.peek(article.id) == nil)
    }

    /// The article with the headline its page gave since, for a row still holding the copy made from
    /// its address (story cards, smart folders, online search, Latest).
    func current(_ article: Article) -> Article {
        article.isPlaceholderTitle ? headlines[article.id] ?? article : article
    }

    /// Priority 1: a card without a journalist's name came on screen (any page). Coalesced for a
    /// moment, then pushed to the front of the queue so its byline pops in within about a second.
    /// - Parameter inEdition: a card of „Ediție pe dată", which reads the real headlines of its cards itself.
    func cardAppeared(_ article: Article, inEdition: Bool = false) {
        if inEdition, dateEdition.cardAppeared(article) { return }
        guard needsAuthor(article), !dateEdition.isHydrating(article.id), !search.completes(article) else { return }
        // Facts already known here travel with it, so the page is read only for what is missing.
        let known = dateOverrides.peek(article.id).map { article.withVerifiedDate($0.date, precision: $0.precision) } ?? article
        visibleAuthorBuffer.append(known.withAuthor(authorOverrides.peek(article.id)))
        guard visibleAuthorTask == nil else { return }
        visibleAuthorTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            // Cards flying past ask for nothing until the page rests.
            await ScrollActivity.shared.rest()
            guard let self else { return }
            let batch = self.visibleAuthorBuffer
            self.visibleAuthorBuffer = []
            self.visibleAuthorTask = nil
            await self.enrichment.enqueue(batch, priority: .visible)
            self.runEnrichment()
        }
    }

    /// Priority 2: after every feed / Latest refresh, every article without a journalist (Latest,
    /// every story's lead and cluster members in all categories, then the rest of the feed shown
    /// in the last 36 hours, newest first) is queued; each URL is inspected at most once ever.
    private func scheduleEnrichment() {
        let cutoff = Date.now.addingTimeInterval(-36 * 3600)
        let latest: [Article] = wire.map(\.article)
        let ranked: [Article] = visibleStories.flatMap(\.allArticles)
        let recent: [Article] = cachedArticles.filter { $0.publishedAt >= cutoff }.sorted { $0.publishedAt > $1.publishedAt }
        let missing = (latest + ranked + recent).filter { self.needsAuthor($0) }
            .map { article in self.dateOverrides.peek(article.id).map { article.withVerifiedDate($0.date, precision: $0.precision) } ?? article }
        guard !missing.isEmpty else { return }
        Task { [weak self, enrichment] in
            await enrichment.enqueue(missing, priority: .background)
            self?.runEnrichment()
        }
    }

    /// Works through the queue while the window is visible and Low Power Mode is off (max four
    /// pages at once, 6 s each). Never polls: the task ends as soon as the queue is empty, and
    /// `pauseEnrichment` (idle) cancels it and the in-flight reads. Pages of a site that has no room
    /// for more now (stirileprotv.ro) are waited for with one sleep, until it has.
    private func runEnrichment() {
        guard isBackgroundWorkAllowed, enrichmentTask == nil || isEnrichmentWaiting else { return }
        enrichmentTask?.cancel()
        isEnrichmentWaiting = false
        enrichmentPaused = false
        enrichmentGeneration += 1
        let generation = enrichmentGeneration
        // Background work: efficiency cores, behind drawing and scrolling.
        enrichmentTask = Task(priority: .utility) { [weak self, enrichment] in
            await enrichment.setPaused(false, epoch: generation)
            while !Task.isCancelled {
                await enrichment.drain(onBatch: { [weak self] found in
                                           await ScrollActivity.shared.rest()
                                           await self?.applyAuthors(found)
                                           await self?.scheduleMemoryRelief()
                                       },
                                       onDates: { [weak self] found in
                                           await ScrollActivity.shared.rest()
                                           await self?.applyDates(found)
                                       },
                                       onEdits: { [weak self] found in
                                           await ScrollActivity.shared.rest()
                                           await self?.applyEdits(found)
                                       },
                                       onImages: { [weak self] found in await self?.applyImages(found) },
                                       onHeadlines: { [weak self] found in
                                           await ScrollActivity.shared.rest()
                                           await self?.applyHeadlines(found)
                                       })
                // Items queued just as the drain finished: drain again, otherwise stop. A paused
                // or empty service returns at once, so this never spins.
                guard !Task.isCancelled, !(await enrichment.isPaused), let next = await enrichment.nextStart() else { break }
                let rest = next.timeIntervalSinceNow
                guard rest > 0 else { continue }
                guard self?.waitForEnrichment(generation) == true else { return }
                // At least half a minute, so that pages are read a few at a time, not one per wake-up.
                try? await Task.sleep(for: .seconds(max(30, rest)), tolerance: .seconds(10))
                guard !Task.isCancelled else { return }
                self?.isEnrichmentWaiting = false
            }
            guard let self, self.enrichmentGeneration == generation else { return }
            self.enrichmentTask = nil
            self.scheduleMemoryRelief()
        }
    }

    /// The queue only holds pages their site has no room for: cards shown meanwhile start it again.
    private func waitForEnrichment(_ generation: Int) -> Bool {
        guard enrichmentGeneration == generation else { return false }
        isEnrichmentWaiting = true
        return true
    }
    @ObservationIgnored private var isEnrichmentWaiting = false

    /// Cancels the drain and every in-flight author request now; the queue is kept.
    private func pauseEnrichment() {
        guard enrichmentTask != nil || !enrichmentPaused else { return }
        enrichmentTask?.cancel()
        enrichmentTask = nil
        isEnrichmentWaiting = false
        enrichmentGeneration += 1
        let generation = enrichmentGeneration
        enrichmentPaused = true
        Task { [enrichment] in await enrichment.setPaused(true, epoch: generation) }
    }
    @ObservationIgnored private var enrichmentPaused = false

    /// One batch of bylines (already persisted and indexed): a single observable change, so cards
    /// update in place with no list reset; the cached copies used for ranking, the briefing and
    /// search fallbacks carry them too.
    func applyAuthors(_ found: [String: String]) {
        guard !found.isEmpty else { return }
        authorOverrides.merge(found)
        if cachedArticles.contains(where: { found[$0.id] != nil }) {
            cachedArticles = cachedArticles.map { article in found[article.id].map(article.withAuthor) ?? article }
        }
        dateEdition.applyAuthors(found)
    }

    /// Publication dates read from article pages (already persisted): one observable change, so
    /// every card, row and the date edition show the exact date at once; the cached copies used
    /// for ranking carry them too.
    func applyDates(_ results: [String: VerifiedDate?]) {
        guard !results.isEmpty else { return }
        undatedIDs.merge(results.filter { $0.value == nil }.mapValues { _ in true })
        let found = results.compactMapValues { $0 }
        guard !found.isEmpty else { return }
        dateOverrides.merge(found)
        if cachedArticles.contains(where: { found[$0.id] != nil }) {
            cachedArticles = cachedArticles.map { article in
                found[article.id].map { article.withVerifiedDate($0.date, precision: $0.precision) } ?? article
            }
        }
        // A Latest row takes the place its page's own publication time gives it.
        let dated = Dictionary(wire.compactMap { item -> (String, Article)? in
            guard let date = found[item.id] else { return nil }
            let article = item.article.withVerifiedDate(date.date, precision: date.precision)
            return article == item.article ? nil : (item.id, article)
        }, uniquingKeysWith: { a, _ in a })
        if !dated.isEmpty { wire = LatestWire.applying(dated, to: wire) }
        dateEdition.applyDates(found)
        briefing.applyDates(found)
        search.applyDates(found)
    }

    /// Edit times read from article pages (already persisted): Latest and the feed show them.
    func applyEdits(_ found: [String: Date]) {
        guard !found.isEmpty else { return }
        if wire.contains(where: { found[$0.id] != nil }) {
            wire = wire.map { item in
                var copy = item
                copy.article = item.article.withOutletUpdate(found[item.id])
                return copy
            }
        }
        if cachedArticles.contains(where: { found[$0.id] != nil }) {
            cachedArticles = cachedArticles.map { $0.withOutletUpdate(found[$0.id]) }
        }
    }

    /// Thumbnails read from article pages (already persisted) for rows whose feed gave none: the
    /// resolver knows them (cards on screen), and so do the cached copies used for the next ranking.
    func applyImages(_ found: [String: URL]) {
        guard cachedArticles.contains(where: { $0.imageURL == nil && found[$0.id] != nil }) else { return }
        var pages: [URL: URL] = [:]
        cachedArticles = cachedArticles.map { article in
            guard article.imageURL == nil, let image = found[article.id] else { return article }
            pages[article.url] = image
            var copy = article
            copy.imageURL = image
            return copy
        }
        Task { [pages] in
            for (page, image) in pages { await ArticleImageResolver.shared.record(image, forArticle: page) }
        }
    }

    /// The picture to show for an article on any card or row.
    func picture(for article: Article) -> URL? { pageImages[article.id] ?? article.imageURL }

    /// The reader found the picture the article's own page leads with (already persisted by
    /// `ArticleContentService`): a card that shows another one, or none, takes it at once.
    func notePicture(_ url: URL?, for article: Article) {
        guard let url, !PromoImageFilter.isPromo(url) else { return }
        let isShownWrong = { (copy: Article) in copy.id == article.id && copy.withPageImage(url) != copy }
        let inFeed = cachedArticles.contains(where: isShownWrong), inWire = wire.contains { isShownWrong($0.article) }
        let isNew = pageImages.peek(article.id).map { !ImageIdentity.same($0, url) } ?? isShownWrong(article)
        guard isNew || inFeed || inWire else { return }
        pageImages.set(url, for: article.id)
        if inFeed { cachedArticles = cachedArticles.map { isShownWrong($0) ? $0.withPageImage(url) : $0 } }
        if inWire {
            wire = wire.map { item in
                guard isShownWrong(item.article) else { return item }
                var copy = item
                copy.article = item.article.withPageImage(url)
                return copy
            }
        }
        Task { await ArticleImageResolver.shared.record(url, forArticle: article.url) }
    }

    /// Headlines read from the pages of stories known by their address alone (already persisted).
    private func applyHeadlines(_ found: [Article]) {
        let pages = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        headlines.merge(pages)
        if cachedArticles.contains(where: { $0.needsTitleHydration && pages[$0.id] != nil }) {
            cachedArticles = cachedArticles.map { pages[$0.id]?.merged(with: $0) ?? $0 }
        }
        dateEdition.applyHeadlines(pages)
        briefing.applyHeadlines(pages)
    }

    /// The reader extracted the page's own publication date (already persisted by
    /// `ArticleContentService`): an unknown date becomes verified everywhere at once.
    func notePublished(_ date: VerifiedDate?, for article: Article) {
        guard let date else { return }
        if article.hasVerifiedDate, CalendarDay(containing: date.date) > CalendarDay(containing: article.publishedAt) { return }
        applyDates([article.id: date])
    }

    /// The date is unknown but a page read is still pending (show "Se verifică data…").
    func isVerifyingDate(_ article: Article) -> Bool {
        publishedDate(for: article) == nil && undatedIDs[article.id] == nil
    }

    /// The reader extracted a byline (already persisted and indexed by `ArticleContentService`):
    /// show it on every card at once and make sure the URL is never fetched again for it.
    func noteAuthor(_ author: String?, for article: Article) {
        if let author = AuthorNormalizer.normalize(author) { applyAuthors([article.id: author]) }
        Task { [enrichment] in await enrichment.record(author, for: article) }
    }

    private func rerank() async {
        // Rank the last 36 hours; fall back to everything cached when offline for long.
        let cutoff = Date.now.addingTimeInterval(-36 * 3600)
        var candidates = cachedArticles.filter { $0.publishedAt >= cutoff }
        if candidates.count < 30 { candidates = cachedArticles }
        let ranked = await rankingService.rank(articles: candidates, homepageSlugs: homepageSlugs)
        // A page is not rebuilt under a moving finger.
        await ScrollActivity.shared.rest()
        stories = ranked
        applyFilters()
        briefing.feedChanged()
        // „Breaking acum" and „Subiectele zilei" from the same local data, once per pass.
        let sources = enabledSources
        let trends = await rankingService.trends(stories: visibleStories,
                                                 articles: candidates.filter { sources.contains($0.source) })
        applyTrends(spikes: trends.spikes, topics: trends.topics)
    }

    private func applyFilters() {
        // Assigned only when they really changed: every assignment re-renders the pages reading them.
        let visible = stories.filter { story in
            (!hideNoise || !story.isNoise) && enabledSources.contains(story.lead.source)
        }
        if visible != visibleStories { visibleStories = visible }
        // The quick filter bar lives on Astăzi and Latest only; other pages stay unfiltered.
        let filters = quickFilters
        let layout = TodayLayout(stories: filters.isActive ? visible.filter { story in
            filters.allows(story.lead, isRead: readIDs.contains(story.lead.id))
        } : visible)
        if layout != today { today = layout }
    }

    /// The date edition through the same filters and layout as Astăzi.
    var dateEditionLayout: TodayLayout {
        let filters = quickFilters
        // A chosen part of a site is shown whole, its horoscope too.
        let isChosenPart = !dateEdition.subsites.isEmpty
        let stories = dateEdition.shownStories.filter { story in
            (!hideNoise || isChosenPart || !story.isNoise) && enabledSources.contains(story.lead.source)
                && (!filters.isActive || filters.allows(story.lead, isRead: readIDs.contains(story.lead.id)))
        }
        return TodayLayout(stories: stories)
    }

    // MARK: Auto refresh (battery aware)

    /// One coalescable timer, only while visible and not in Low Power Mode (cancelled, not
    /// skipped, otherwise). `firstDelay` re-arms it for the rest of the interval on restore.
    private func scheduleAutoRefresh(firstDelay: TimeInterval? = nil) {
        cancelAutoRefresh()
        guard isBackgroundWorkAllowed, let interval = catchUpPolicy.interval else { return }
        let first = firstDelay ?? catchUpPolicy.nextFireDelay(lastRefreshAt: lastRefresh).map { max($0, 30) } ?? interval
        autoRefreshTask = Task { [weak self] in
            var delay = first
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(delay), tolerance: .seconds(max(1, delay * 0.1)))
                guard !Task.isCancelled, let self else { return }
                await self.refresh()
                delay = interval
            }
        }
    }

    private func cancelAutoRefresh() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
    }

    // MARK: Lists per destination

    func stories(for item: SidebarItem) -> [RankedStory] {
        switch item {
        case .today, .top:
            Array(visibleStories.prefix(60))
        case .search, .briefing, .dateEdition, .onlineSearch, .smartFolder:
            []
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
        if isWorkspaceVisible {
            // A link followed inside a tab replaces that tab's article (or focuses its tab).
            tabs.navigateActive(to: article)
            pruneReaderModels()
        } else if path.last != article {
            path.append(article)
        }
        noteOpened(article)
    }

    /// History, read marker and library refresh for an article put on screen.
    func noteOpened(_ article: Article) {
        let wasRead = readIDs.contains(article.id)
        readIDs.insert(article.id)
        Task {
            await store?.recordRead(article)
            await reloadLibrary()
            if !wasRead { refreshSmartFolderCounts() }
        }
    }

    /// Read markers written elsewhere (a smart folder's „Marchează toate ca citite").
    func noteMarkedRead(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        readIDs.formUnion(ids)
    }

    /// Read markers replaced by a sync.
    func reloadReads(_ ids: Set<String>) {
        if ids != readIDs { readIDs = ids }
    }

    // MARK: Read / unread

    func isRead(_ article: Article) -> Bool { readIDs.contains(article.id) }

    func setRead(_ article: Article, _ read: Bool) {
        if read { readIDs.insert(article.id) } else { readIDs.remove(article.id) }
        Task { [weak self, store] in
            if read { await store?.markRead(id: article.id) } else { await store?.markUnread(id: article.id) }
            self?.refreshSmartFolderCounts()
        }
    }

    func toggleRead(_ article: Article) { setRead(article, !isRead(article)) }

    // MARK: Author filter

    /// Clicking a byline: everything that journalist signed, at any time ("Autori" + "Oricând" +
    /// "Cercetare profundă"), shown with a dismissible "Autor: <Nume> ×" chip.
    func filterByAuthor(_ name: String) {
        guard let name = AuthorNormalizer.normalize(name) else { return }
        path.removeAll()
        isWorkspaceVisible = false
        editorialSheet = nil
        selection = .search
        search.showAuthor(name)
        searchText = name
    }

    func clearAuthorFilter() {
        leaveSearch()
    }

    var authorFilter: String? {
        search.isActive && search.query.mode == .author ? search.query.trimmed : nil
    }

    func story(containing article: Article) -> RankedStory? {
        stories.first { story in story.allArticles.contains { $0.id == article.id } }
            ?? dateEdition.stories.first { story in story.allArticles.contains { $0.id == article.id } }
    }

    /// The article in front: the active tab's (in the tab workspace) or the pushed reader's.
    var currentArticle: Article? { isWorkspaceVisible ? tabs.active?.item : path.last }

    /// A list (feed, Latest, search, library) is what the window shows: no reader in front.
    var isFeedOnScreen: Bool { !isWorkspaceVisible && path.isEmpty }

    func isSaved(_ article: Article) -> Bool { savedIDs.contains(article.id) }

    // MARK: Video

    /// Articles whose page was found to contain a video this session.
    private(set) var videoArticleIDs: Set<String> = []

    func hasVideo(_ article: Article) -> Bool {
        article.showsVideo || videoArticleIDs.contains(article.id)
    }

    func noteVideo(in article: Article) {
        guard videoArticleIDs.insert(article.id).inserted, article.hasVideo != true else { return }
        // "Doar video" finds it from now on.
        let known = article.withVideo(VideoFacts(hasVideo: true))
        Task { [store] in _ = await store?.storeHydrated([known]) }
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
        history = []
        Task {
            await store?.clearHistory()
            await reloadLibrary()
        }
    }

    func removeFromHistory(_ article: Article) {
        history.removeAll { $0.id == article.id }
        Task {
            await store?.removeFromHistory(id: article.id)
            await reloadLibrary()
        }
    }

    func reloadLibrary() async {
        guard let store else { return }
        saved = await store.savedEntries()
        history = await store.historyEntries()
        savedIDs = Set(saved.map(\.id))
    }

    // MARK: Backup

    var backupSettings: NewsBackup.Settings {
        var settings = NewsBackup.Settings()
        settings.refreshIntervalMinutes = refreshInterval.rawValue
        settings.theme = "system"
        settings.readerFontScale = readerFontScale
        settings.hideNoise = hideNoise
        settings.disabledSources = (defaults.stringArray(forKey: Keys.disabledSources) ?? []).sorted()
        settings.maxStorageMB = storage.limit.rawValue
        settings.autoClearInterval = storage.interval.rawValue
        settings.quickFilters = .init(hardNewsOnly: quickFilters.hardNewsOnly, hideRead: quickFilters.hideRead, hideClickbait: quickFilters.hideClickbait)
        return settings
    }

    /// Applies an already checked backup, then shows it everywhere: library, read marks, sources
    /// (with their first articles and logos), alert rules and, when replacing, settings.
    func restore(_ file: NewsBackup, mode: BackupImportMode) async throws -> BackupImportResult {
        guard let store else { throw BackupError.database }
        let result = try await store.importBackup(file, mode: mode)
        await customSources.load()
        customSources.onChange?([], [])
        readIDs = await store.readIDs()
        await reloadLibrary()
        await loadSmartFolders()
        alertSettings = file.alerts.applied(to: alertSettings, mode: mode, sourceIDs: result.sourceIDs)
        if mode == .replaceSettings {
            apply(file.settings, sourceIDs: result.sourceIDs)
            // Turning alerts on may ask for the system's permission.
            if file.alerts.isEnabled != alertSettings.isEnabled { await setAlertsEnabled(file.alerts.isEnabled) }
        }
        Task {
            await customSources.fetchMissingLogos()
            if result.sourcesAdded > 0 { await refresh() }
        }
        return result
    }

    private func apply(_ settings: NewsBackup.Settings, sourceIDs: [String: String]) {
        if let value = settings.refreshIntervalMinutes.flatMap(RefreshInterval.init(rawValue:)) { refreshInterval = value }
        if let value = settings.readerFontScale, value.isFinite { readerFontScale = min(max(value, 0.8), 1.6) }
        if let value = settings.hideNoise { hideNoise = value }
        if let value = settings.maxStorageMB.flatMap(StorageLimit.init(rawValue:)) { storage.limit = value }
        if let value = settings.autoClearInterval.flatMap(AutoClearInterval.init(rawValue:)) { storage.interval = value }
        if let value = settings.quickFilters {
            quickFilters = QuickFilters(hardNewsOnly: value.hardNewsOnly, hideRead: value.hideRead, hideClickbait: value.hideClickbait ?? quickFilters.hideClickbait)
        }
        if let disabled = settings.disabledSources {
            let all = Set(allSources)
            let visible = all.subtracting(disabled.compactMap { NewsSource(rawValue: sourceIDs[$0] ?? $0) })
            if !visible.isEmpty { enabledSources = visible }
        }
    }

    func openInSafari(_ article: Article) {
        openURLInSafari(article.url)
    }

    /// Safari when installed, else the default browser. Only http(s) URLs are opened.
    func openURLInSafari(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return }
        let safari = URL(fileURLWithPath: "/Applications/Safari.app")
        if FileManager.default.fileExists(atPath: safari.path(percentEncoded: false)) {
            NSWorkspace.shared.open([url], withApplicationAt: safari, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    func copyLink(_ article: Article) {
        writeToPasteboard(article.url.absoluteString)
    }

    // MARK: Citations & export

    enum CopyFormat {
        /// `Titlu — Autor, Sursă (DD.MM.YYYY HH:mm) | URL`.
        case reference
        /// `[Titlu](URL)`.
        case markdownLink
        /// Title, byline, link and the clean body text.
        case cleanText
    }

    /// Copies an editorial citation of `article`; `content` is the reader's extracted body if any.
    func copy(_ format: CopyFormat, _ article: Article, content: ExtractedArticle? = nil) {
        let author = AuthorNormalizer.best([content?.author, author(for: article)])
        switch format {
        case .reference:
            writeToPasteboard(Citation.reference(article, author: author, title: content?.title, date: content?.verifiedDate ?? publishedDate(for: article)))
            showPill("Referința a fost copiată")
        case .markdownLink:
            writeToPasteboard(Citation.markdownLink(article, title: content?.title))
            showPill("Linkul Markdown a fost copiat")
        case .cleanText:
            if let content {
                writeToPasteboard(Citation.cleanText(article, author: author, content: content))
                showPill("Textul articolului a fost copiat")
                return
            }
            // Cached body when available (no network); otherwise extracted once, like the reader.
            Task { [contentService] in
                let extracted = try? await contentService.content(for: article)
                self.writeToPasteboard(Citation.cleanText(article, author: AuthorNormalizer.best([extracted?.author, author]), content: extracted))
                self.showPill("Textul articolului a fost copiat")
            }
        }
    }

    func writeToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Native save panel for a Markdown document.
    func exportMarkdown(_ markdown: String, fileName: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText]
        panel.nameFieldStringValue = MarkdownExporter.fileName(fileName)
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(markdown.utf8).write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    func exportSaved() {
        let entries = saved.map { ExportEntry(article: $0.article, author: author(for: $0.article), date: $0.date) }
        exportMarkdown(MarkdownExporter.collection(title: "Articole salvate", entries: entries),
                       fileName: "NewsRo – Articole salvate \(CalendarDay(containing: .now).iso)")
    }

    // MARK: Alerts

    /// Master switch: turning it on asks macOS for permission first and stays off if refused.
    func setAlertsEnabled(_ enabled: Bool) async {
        guard enabled else {
            alertSettings.isEnabled = false
            return
        }
        if notifications.permission != .authorized {
            guard await notifications.requestPermission() else { return }
        }
        var settings = alertSettings
        settings.isEnabled = true
        settings.enabledAt = .now
        alertSettings = settings
    }

    func sendTestNotification() async {
        await notifications.sendTest(sample: visibleWire.first?.article ?? visibleStories.first?.lead)
    }

    /// Matches fresh feed and Latest items against the rules, skips anything already notified
    /// (SQLite log by canonical URL) and delivers at most three banners or one summary.
    func evaluateAlerts() async {
        let settings = alertSettings
        guard settings.isEnabled, settings.hasRules, notifications.permission == .authorized, let store else { return }
        if let quiet = settings.quietHours, quiet.contains(.now) { return }
        let matches = AlertMatcher.candidates(in: cachedArticles + wire.map(\.article), settings: settings)
        guard !matches.isEmpty else { return }
        let claimed = Set(await store.claimUnsentAlerts(matches.map(\.article.id)))
        let items = matches.filter { claimed.contains($0.article.id) }.map { AlertItem(article: $0.article, reason: $0.reason) }
        await notifications.deliver(AlertDelivery.plan(items))
    }

    private func alertSettingsChanged() {
        let settings = alertSettings
        let keepRunning = settings.isEnabled && settings.backgroundCheck != .off
        defaults.set(keepRunning, forKey: Keys.keepRunningForAlerts)
        if keepRunning != automaticTerminationDisabled {
            automaticTerminationDisabled = keepRunning
            // The bundle opts into automatic termination; a windowless alert check must not be killed.
            if keepRunning {
                ProcessInfo.processInfo.disableAutomaticTermination("Alerte NewsRo")
            } else {
                ProcessInfo.processInfo.enableAutomaticTermination("Alerte NewsRo")
            }
        }
        scheduleAlertChecks()
    }

    /// Optional background check (15/30 min) so alerts arrive while the window is hidden,
    /// minimized or closed: the only timer that may run while idle. Off by default; none at all
    /// in Low Power Mode or while the visible app's auto-refresh already covers it; 25 %
    /// tolerance so macOS coalesces the wakeup. Re-created only when its schedule changes.
    private func scheduleAlertChecks() {
        let schedule = BackgroundAlertSchedule.make(alertsEnabled: alertSettings.isEnabled,
                                                    checkInterval: alertSettings.backgroundCheck.seconds,
                                                    lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled, activity: activity,
                                                    autoRefreshOn: refreshInterval.duration != nil)
        guard schedule != alertSchedule || (schedule != nil && alertCheckTask == nil) else { return }
        alertCheckTask?.cancel()
        alertCheckTask = nil
        alertSchedule = schedule
        guard let schedule else { return }
        alertCheckTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(schedule.interval), tolerance: .seconds(schedule.tolerance))
                guard !Task.isCancelled, let self else { return }
                await self.refresh()
            }
        }
    }

    private func openFromNotification(_ article: Article) {
        showMainWindowIfNeeded()
        if search.isActive { searchText = "" }
        if !tabs.isEmpty {
            openInNewTab(article)
        } else {
            path = []
            open(article)
        }
    }

    private func openAlertSummary() {
        showMainWindowIfNeeded()
        if search.isActive { searchText = "" }
        selection = .latest
    }

    private func showMainWindowIfNeeded() {
        if !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) { openMainWindow?() }
    }

    // MARK: Reader font size

    func increaseFont() { readerFontScale = min(1.6, (readerFontScale + 0.1).rounded(toPlaces: 1)) }
    func decreaseFont() { readerFontScale = max(0.8, (readerFontScale - 0.1).rounded(toPlaces: 1)) }
    func resetFont() { readerFontScale = 1.0 }

    // MARK: Custom sources

    /// A custom source was added, toggled, renamed or removed: newly added sources start
    /// visible with their first articles (already exact-dated and bylined from the feed) and
    /// go through revision tracking, ranking, enrichment and alerts like any outlet.
    private func customSourcesChanged(added: [CustomSource], articles: [Article]) {
        let active = Set(allSources)
        let disabled = Set(defaults.stringArray(forKey: Keys.disabledSources) ?? [])
        var visible = enabledSources.intersection(active)
        for source in active where source.isCustom && !disabled.contains(source.rawValue) { visible.insert(source) }
        for source in added { visible.insert(source.source) }
        if visible != enabledSources { enabledSources = visible }
        // Articles of removed or disabled custom sources leave the feed (saved / history stay).
        cachedArticles.removeAll { $0.source.isCustom && !active.contains($0.source) }
        wire.removeAll { $0.article.source.isCustom && !active.contains($0.article.source) }
        if latestSourceFilter.map({ !active.contains($0) }) == true { latestSourceFilter = nil }
        if case .source(let selected) = selection, selected.isCustom, !active.contains(selected) { selection = .today }
        Task { [weak self] in
            guard let self else { return }
            if !articles.isEmpty, let store = self.store {
                let tracked = await store.trackRevisions(articles)
                await store.upsert(tracked)
                let fresh = await store.applyingAuthors(tracked)
                let ids = Set(fresh.map(\.id))
                self.cachedArticles = fresh + self.cachedArticles.filter { !ids.contains($0.id) }
                self.scheduleEnrichment()
            }
            await self.rerank()
            await self.reloadSourceHealth()
            await self.customSources.reloadCounts()
        }
    }

    // MARK: Cache

    func clearCaches() async {
        await storage.cleanNow()
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let factor = pow(10, Double(places))
        return (self * factor).rounded() / factor
    }
}
