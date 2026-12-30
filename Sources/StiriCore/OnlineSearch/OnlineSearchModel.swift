import Foundation
import Observation

/// State of the "Căutare online" page: what is typed, the chosen outlet, and the two lists.
///
/// A search starts 400 ms after the last key, or at once on Enter or when the outlet changes, and
/// cancels the one before it. Nothing here runs without such an action.
@Observable
@MainActor
public final class OnlineSearchModel {
    /// Rows shown at first, and added by each "Arată mai multe".
    public static let pageSize = 30
    /// Local rows shown at first, so the online section stays in reach.
    public static let localPreview = 5
    /// Local matches read, also to recognise online results that are already saved.
    public static let localLimit = 500
    /// Shorter texts are searched only on Enter.
    static let minimumLength = 2

    public private(set) var text = ""
    /// nil is "Toate sursele".
    public private(set) var source: NewsSource?
    public private(set) var local: [Article] = []
    /// Without the ones already in `local`.
    public private(set) var online: [NewsSearchResult] = []
    public private(set) var localShown = OnlineSearchModel.localPreview
    public private(set) var onlineShown = OnlineSearchModel.pageSize
    /// Waiting for the typing to pause, or for an answer.
    public private(set) var isWorking = false
    public private(set) var failure: NewsSearchFailure?
    /// "Caută în toți anii" for the search shown; nil until it is asked for.
    public private(set) var allYears: AllYearsProgress?
    /// The search the lists belong to; nil before the first one.
    public private(set) var shown: Request?

    public struct Request: Hashable, Sendable {
        public var query: String
        public var source: NewsSource?
        public var sourceDomain: String? { source.map(NewsSearchURL.domain) }
    }

    /// Outlet pages found behind Google News links, so a second click opens at once.
    @ObservationIgnored public var resolved: [String: URL] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The search `task` is waiting for or fetching.
    @ObservationIgnored private var pending: Request?
    @ObservationIgnored private var isFetching = false
    @ObservationIgnored private var generation = 0
    /// What `online` and `local` already list.
    @ObservationIgnored private var known = KnownStories()

    // "Caută în toți anii". Each run has a number, so one that was stopped can change nothing any more.
    @ObservationIgnored private var plan: NewsSearchWindow.Plan?
    @ObservationIgnored private var readingTask: Task<Void, Never>?
    @ObservationIgnored private var readingRun = 0
    @ObservationIgnored private var textsTask: Task<Void, Never>?
    @ObservationIgnored private var textsRun = 0
    /// Pages GDELT has answered, and where the next one ends.
    @ObservationIgnored private var textsPages = 0
    @ObservationIgnored private var textsEnd: String?

    private let service: NewsSearchService
    private let gdelt: GdeltSearchService
    private let debounce: Duration
    private let searchLocal: @Sendable (SearchQuery) async -> [Article]

    /// - Parameter service: shared with whoever else asks Google News, so that all keep one pace.
    public init(service: NewsSearchService = NewsSearchService(), gdelt: GdeltSearchService = GdeltSearchService(),
                debounce: Duration = .milliseconds(400),
                searchLocal: @escaping @Sendable (SearchQuery) async -> [Article]) {
        self.service = service
        self.gdelt = gdelt
        self.debounce = debounce
        self.searchLocal = searchLocal
    }

    /// Everything was read and there is nothing to show.
    public var isEmptyAnswer: Bool { shown != nil && !isWorking && failure == nil && local.isEmpty && online.isEmpty }

    /// The current search as a page for the default browser.
    public var browserURL: URL? {
        let request = shown ?? typed
        return NewsSearchURL.buildBrowserSearchURL(query: request.query, sourceDomain: request.sourceDomain)
    }

    private var typed: Request { Request(query: NewsSearchURL.normalized(text), source: source) }

    // MARK: What the person does

    public func update(text: String) {
        guard text != self.text else { return }
        self.text = text
        let request = typed
        // A space at the end, or a letter typed and deleted, is the same search.
        if request == pending { return }
        cancel()
        if request == shown { return }
        guard request.query.count >= Self.minimumLength else {
            if request.query.isEmpty { clear() }
            return
        }
        start(request, after: debounce)
    }

    /// Enter: no waiting. The same search is asked again only if it failed.
    public func submit() {
        let request = typed
        guard !request.query.isEmpty else { return }
        if request == pending, isFetching { return }
        if request == shown, failure == nil, pending == nil { return }
        start(request, isExplicit: true)
    }

    /// nil selects "Toate sursele".
    public func select(_ source: NewsSource?) {
        guard source != self.source else { return }
        self.source = source
        cancel()
        let request = typed
        if !request.query.isEmpty, request != shown { start(request, isExplicit: true) }
    }

    public func retry() { start(typed, isExplicit: true) }

    /// "Oprește", or the page was left: nothing goes on, and what was found stays.
    public func stop() {
        stopAllYears()
        guard isWorking else { return }
        // Local results of this search may be listed already, without the online ones.
        let waiting = shown == nil && isFetching ? pending : nil
        cancel()
        guard let waiting, waiting == typed else { return }
        shown = waiting
        failure = .stopped
    }

    public func showMoreLocal() { localShown += Self.pageSize }
    public func showMoreOnline() { onlineShown += Self.pageSize }

    /// The chosen outlet was removed or switched off in Settings: only the filter changes.
    public func keepSource(in sources: [NewsSource]) {
        if let source, !sources.contains(source) { self.source = nil }
    }

    // MARK: All years

    /// Google News gives at most 100 stories per question, so the same search is asked for a few
    /// stretches of time that cover every year since 2008 (`NewsSearchWindow.Plan`); shorter ones only
    /// when the person asks for more. GDELT, which also reads the text of the stories, is asked beside
    /// it and neither waits for the other. Only the person's click starts this.
    public func searchAllYears(now: Date = .now) {
        guard shown != nil, allYears == nil else { return }
        plan = NewsSearchWindow.Plan(now: now)
        textsPages = 0
        textsEnd = nil
        allYears = AllYearsProgress()
        readPlan()
        readTexts(now: now)
    }

    /// Reads the stretches a stop or a refusal left out, or else the next, shorter ones.
    public func continueAllYears() {
        guard allYears?.isReading == false, plan != nil else { return }
        plan?.startNextPass()
        readPlan()
    }

    /// Asks GDELT again, from where it stopped.
    public func retryTexts() {
        guard allYears?.texts.canRetry == true else { return }
        readTexts()
    }

    /// What was found so far stays, and so does the place where it stopped.
    public func stopAllYears() {
        readingRun += 1
        readingTask?.cancel()
        readingTask = nil
        if allYears?.isReading == true { allYears?.isReading = false }
        textsRun += 1
        textsTask?.cancel()
        textsTask = nil
        if case .searching(let found) = allYears?.texts { allYears?.texts = .stopped(found: found) }
    }

    private func readPlan() {
        guard let request = shown, let first = plan?.next else { return }
        readingRun += 1
        let run = readingRun
        allYears?.isReading = true
        allYears?.failure = nil
        notePlan()
        readingTask = Task { [weak self, service] in
            defer { self?.endReading(run) }
            var window = first
            while true {
                do {
                    let answer = try await service.search(request.query, sourceDomain: request.sourceDomain, window: window)
                    guard let self, self.readingRun == run, !Task.isCancelled else { return }
                    self.merge(answer.results)
                    self.plan?.complete(window, isFull: answer.isFull)
                    self.notePlan()
                    guard let next = self.plan?.next else { return }
                    window = next
                } catch is CancellationError {
                    return
                } catch {
                    guard let self, self.readingRun == run else { return }
                    self.allYears?.failure = error as? NewsSearchFailure ?? .server
                    return
                }
            }
        }
    }

    private func notePlan() {
        guard let plan else { return }
        allYears?.done = plan.done
        allYears?.total = plan.total
        allYears?.older = plan.older.count
    }

    private func endReading(_ run: Int) {
        guard readingRun == run else { return }
        readingTask = nil
        allYears?.isReading = false
    }

    private func readTexts(now: Date = .now) {
        guard let request = shown, let progress = allYears else { return }
        let before = switch progress.texts {
        case .searching(let found), .found(let found), .unavailable(let found), .stopped(let found): found
        case .unsuitable: 0
        }
        textsRun += 1
        let run = textsRun
        allYears?.texts = .searching(found: before)
        textsTask = Task { [weak self, gdelt] in
            var found = before, end = self?.textsEnd
            while true {
                let outcome: AllYearsProgress.Texts
                do {
                    let page = try await gdelt.page(request.query, sourceDomain: request.sourceDomain, before: end, now: now)
                    guard let self, self.textsRun == run, !Task.isCancelled else { return }
                    self.merge(page.results)
                    found += page.results.count
                    end = page.next
                    self.textsPages += 1
                    self.textsEnd = end
                    outcome = end == nil || self.textsPages >= GdeltSearchService.maxPages ? .found(found) : .searching(found: found)
                } catch is CancellationError {
                    return // Whoever cancelled has set the state.
                } catch is GdeltSearchService.UnsuitableQuery {
                    outcome = .unsuitable
                } catch {
                    outcome = .unavailable(found: found)
                }
                guard let self, self.textsRun == run else { return }
                self.allYears?.texts = outcome
                guard case .searching = outcome else {
                    self.textsTask = nil
                    return
                }
            }
        }
    }

    /// Adds what is new, newest first.
    private func merge(_ results: [NewsSearchResult]) {
        let new = known.new(in: results)
        guard !new.isEmpty else { return }
        online = (online + new).sorted { ($0.published?.date ?? .distantPast) > ($1.published?.date ?? .distantPast) }
    }

    // MARK: Searching

    private func clear() {
        shown = nil
        local = []
        online = []
        failure = nil
        forgetAllYears()
    }

    private func forgetAllYears() {
        allYears = nil
        plan = nil
    }

    private func cancel() {
        generation += 1
        stopAllYears()
        task?.cancel()
        task = nil
        pending = nil
        isFetching = false
        isWorking = false
    }

    private func start(_ request: Request, after delay: Duration = .zero, isExplicit: Bool = false) {
        guard !request.query.isEmpty else { return }
        cancel()
        let generation = generation
        pending = request
        isWorking = true
        task = Task { [weak self, service, searchLocal] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self, generation == self.generation else { return }
            self.isFetching = true
            async let answer = Self.answer(service, request, isExplicit: isExplicit)

            let found = await searchLocal(SearchQuery(text: request.query, sources: request.source.map { [$0] } ?? []))
            guard generation == self.generation else { return }
            self.shown = nil
            self.local = found
            self.online = []
            self.known = KnownStories(local: found)
            self.failure = nil
            self.forgetAllYears()
            self.localShown = Self.localPreview
            self.onlineShown = Self.pageSize

            let result = await answer
            guard generation == self.generation else { return }
            switch result {
            case .success(let results): self.online = self.known.new(in: results)
            case .failure(let failure): self.failure = failure
            }
            self.shown = request
            self.task = nil
            self.pending = nil
            self.isFetching = false
            self.isWorking = false
        }
    }

    private nonisolated static func answer(_ service: NewsSearchService, _ request: Request, isExplicit: Bool) async -> Result<[NewsSearchResult], NewsSearchFailure> {
        do {
            return .success(try await service.search(request.query, sourceDomain: request.sourceDomain, isExplicit: isExplicit))
        } catch {
            return .failure(NewsSearchService.failure(for: error))
        }
    }
}
