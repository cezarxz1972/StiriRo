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
    @ObservationIgnored private var allYearsTask: Task<Void, Never>?
    @ObservationIgnored private var textsTask: Task<Void, Never>?

    private let service: NewsSearchService
    private let gdelt: GdeltSearchService
    private let yearPause: Duration
    private let debounce: Duration
    private let searchLocal: @Sendable (SearchQuery) async -> [Article]

    public init(service: NewsSearchService = NewsSearchService(), gdelt: GdeltSearchService = GdeltSearchService(),
                debounce: Duration = .milliseconds(400), yearPause: Duration = .seconds(1),
                searchLocal: @escaping @Sendable (SearchQuery) async -> [Article]) {
        self.service = service
        self.gdelt = gdelt
        self.yearPause = yearPause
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

    public func showMoreLocal() { localShown += Self.pageSize }
    public func showMoreOnline() { onlineShown += Self.pageSize }

    /// The chosen outlet was removed or switched off in Settings: only the filter changes.
    public func keepSource(in sources: [NewsSource]) {
        if let source, !sources.contains(source) { self.source = nil }
    }

    // MARK: All years

    /// Google News gives at most 100 stories per question, so the same search is asked year by year,
    /// and a year that fills the list month by month. GDELT, which also reads the text of the stories,
    /// is asked beside it. Only the person's click starts this.
    public func searchAllYears(now: Date = .now) {
        guard let request = shown, allYears?.isRunning != true else { return }
        let generation = generation
        var plan = NewsSearchWindow.Plan(now: now)
        allYears = AllYearsProgress(total: plan.total)
        onlineShown = max(onlineShown, Self.pageSize)
        textsTask = Task { [weak self, gdelt] in
            let answer: Result<[NewsSearchResult], NewsSearchFailure>
            do {
                answer = .success(try await gdelt.search(request.query, sourceDomain: request.sourceDomain, now: now))
            } catch is CancellationError {
                return
            } catch {
                answer = .failure(error as? NewsSearchFailure ?? .server)
            }
            guard let self, self.generation == generation, !Task.isCancelled else { return }
            switch answer {
            case .success(let results):
                self.merge(results)
                self.allYears?.texts = .found(results.count)
            case .failure: self.allYears?.texts = .unavailable
            }
        }
        allYearsTask = Task { [weak self, service, yearPause, textsTask] in
            while let window = plan.next() {
                do {
                    let answer = try await service.search(request.query, sourceDomain: request.sourceDomain, window: window)
                    if answer.isFull { plan.split(window) }
                    guard let self, self.generation == generation, !Task.isCancelled else { return }
                    self.merge(answer.results)
                    self.allYears?.done += 1
                    self.allYears?.total = plan.total
                    try await Task.sleep(for: yearPause)
                } catch is CancellationError {
                    return
                } catch {
                    guard let self, self.generation == generation, !Task.isCancelled else { return }
                    self.allYears?.failure = error as? NewsSearchFailure ?? .server
                    break
                }
            }
            await textsTask?.value
            guard let self, self.generation == generation, !Task.isCancelled else { return }
            self.allYears?.isRunning = false
        }
    }

    /// What was found so far stays.
    public func stopAllYears() {
        allYearsTask?.cancel()
        textsTask?.cancel()
        allYearsTask = nil
        textsTask = nil
        allYears?.isRunning = false
    }

    /// Adds what is new, newest first.
    private func merge(_ results: [NewsSearchResult]) {
        let new = NewsSearchParser.excluding(local, from: results)
        online = NewsSearchParser.deduplicated(online + new).sorted { ($0.published?.date ?? .distantPast) > ($1.published?.date ?? .distantPast) }
    }

    // MARK: Searching

    private func clear() {
        shown = nil
        local = []
        online = []
        failure = nil
        allYears = nil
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
            self.failure = nil
            self.allYears = nil
            self.localShown = Self.localPreview
            self.onlineShown = Self.pageSize

            let result = await answer
            guard generation == self.generation else { return }
            switch result {
            case .success(let results): self.online = NewsSearchParser.excluding(found, from: results)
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
