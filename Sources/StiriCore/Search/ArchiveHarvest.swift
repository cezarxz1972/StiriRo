import Foundation

/// Where one outlet stands in a multi-page archive search.
public enum SourceHarvestState: Sendable, Equatable {
    case idle
    case loading
    /// Last page was full: more pages exist ("+ mai multe pagini").
    case hasMore
    /// The outlet ran out of results ("✓ complet").
    case complete
    /// Timed out, rate-limited or failed; never dropped silently ("Reîncearcă").
    case failed(String)
}

extension SourceHarvestState {
    public var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}

public struct SourceHarvestStatus: Sendable, Equatable {
    public var state: SourceHarvestState = .idle
    public var pagesFetched = 0
    /// Distinct results this outlet returned so far.
    public var resultCount = 0
    /// Next page to request.
    public var nextPage = 1
    /// The diacritic-free retry contributed results.
    public var usedASCIIFallback = false

    public init() {}

    public var canContinue: Bool {
        switch state {
        case .hasMore, .idle, .failed: true
        case .loading, .complete: false
        }
    }
}

/// One step of progress: an outlet's new (deduplicated) results and its status after a page.
public struct ArchiveHarvestUpdate: Sendable {
    public var source: NewsSource
    public var articles: [Article]
    public var status: SourceHarvestStatus
}

/// Per-outlet paging bookkeeping, deduplicated by canonical URL. Pure value logic, so paging,
/// exhaustion and retry are testable without a network.
public struct ArchiveHarvestLedger: Sendable {
    public private(set) var statuses: [NewsSource: SourceHarvestStatus] = [:]
    private var seen: [NewsSource: Set<String>] = [:]

    public init(sources: [NewsSource] = NewsSource.allCases) {
        for source in sources { statuses[source] = SourceHarvestStatus() }
    }

    public func status(_ source: NewsSource) -> SourceHarvestStatus { statuses[source] ?? SourceHarvestStatus() }

    public mutating func begin(_ source: NewsSource) {
        statuses[source, default: SourceHarvestStatus()].state = .loading
    }

    /// Records one page; returns only articles not seen before from this outlet.
    /// - Parameter articles: nil when the page failed.
    public mutating func record(_ source: NewsSource, page: Int, articles: [Article]?, failure: String = "Indisponibil",
                                usedFallback: Bool = false) -> [Article] {
        var status = statuses[source] ?? SourceHarvestStatus()
        guard let articles else {
            // The same page is retried next time.
            status.state = .failed(failure)
            status.nextPage = page
            statuses[source] = status
            return []
        }
        var known = seen[source] ?? []
        let fresh = articles.filter { known.insert($0.id).inserted }
        seen[source] = known
        status.pagesFetched += 1
        status.resultCount += fresh.count
        status.nextPage = page + 1
        if usedFallback && !fresh.isEmpty { status.usedASCIIFallback = true }
        // An empty page, a short page, or a page that only repeats earlier results (outlets that
        // answer any page number past the end with their last page) means the outlet is done.
        let threshold = ArchiveSearchProvider.fullPageThreshold(for: source)
        status.state = fresh.isEmpty || articles.count < threshold ? .complete : .hasMore
        statuses[source] = status
        return fresh
    }

    public var totalResults: Int { statuses.values.reduce(0) { $0 + $1.resultCount } }
    public var isFinished: Bool { statuses.values.allSatisfy { if case .loading = $0.state { false } else { true } } }
}

extension ArchiveSearchService {
    /// One page from one outlet within the time budget, with the diacritic-free retry when an
    /// outlet that may be diacritic-sensitive answers a query with diacritics sparsely.
    /// nil = failed or timed out.
    public func fetchPage(source: NewsSource, query: String, page: Int) async -> (articles: [Article]?, usedFallback: Bool) {
        let client = client, timeout = perSourceTimeout, health = health
        let result = await withTimeout(timeout) {
            await Self.fetchReporting(source: source, query: query, page: page, client: client)
        }
        let snapshot = result?.health ?? SourceHealthSnapshot(
            source: source, channel: .archive, httpStatus: nil, itemCount: 0, strategy: .primary,
            endpoint: "—", error: "Timp de așteptare depășit")
        await health.record(snapshot)
        guard var articles = result?.articles else { return (nil, false) }
        var usedFallback = false
        if ArchiveSearchProvider.mayBeDiacriticSensitive(source),
           articles.count < Self.sparseThreshold,
           let ascii = ArchiveSearchProvider.asciiVariant(of: query), !Task.isCancelled {
            let retry = await withTimeout(timeout) {
                await Self.fetchReporting(source: source, query: ascii, page: page, client: client)
            }
            if let extra = retry?.articles, !extra.isEmpty {
                let merged = SearchMatcher.merge(local: articles, remote: extra)
                usedFallback = merged.count > articles.count
                articles = merged
            }
        }
        return (articles, usedFallback)
    }

    /// Fewer results than this on a page triggers the diacritic-free retry.
    static let sparseThreshold = 5

    /// Pages through every outlet concurrently (pages in order within an outlet), reporting each
    /// page through `onUpdate` as it lands. An outlet stops early once it runs out; cancelling the
    /// calling task stops everything in flight. Returns the final ledger.
    ///
    /// - Parameters:
    ///   - ledger: earlier progress to continue from (deep scan after the first pages, retry).
    ///   - maxPages: pages to fetch per outlet in this call.
    public func harvest(
        _ query: SearchQuery, sources: [NewsSource], ledger: ArchiveHarvestLedger? = nil, maxPages: Int,
        onUpdate: @escaping @Sendable (ArchiveHarvestUpdate) async -> Void
    ) async -> ArchiveHarvestLedger {
        let text = query.trimmed
        var ledger = ledger ?? ArchiveHarvestLedger(sources: sources)
        guard !text.isEmpty, maxPages > 0 else { return ledger }
        let targets = sources.filter { ledger.status($0).canContinue }
        for source in targets { ledger.begin(source) }
        let start = ledger
        let finished = await withTaskGroup(of: (NewsSource, ArchiveHarvestLedger).self) { group in
            for source in targets {
                group.addTask {
                    var local = start
                    let first = local.status(source).nextPage
                    for page in first..<(first + maxPages) {
                        if Task.isCancelled { break }
                        let (articles, usedFallback) = await self.fetchPage(source: source, query: text, page: page)
                        if Task.isCancelled { break }
                        let fresh = local.record(source, page: page, articles: articles,
                                                 failure: "Sursa nu a răspuns (timp depășit sau limită de cereri)",
                                                 usedFallback: usedFallback)
                        var status = local.status(source)
                        let more = status.state == .hasMore && page < first + maxPages - 1
                        if more { status.state = .loading }
                        await onUpdate(ArchiveHarvestUpdate(source: source, articles: fresh, status: status))
                        guard more else { break }
                    }
                    return (source, local)
                }
            }
            var merged = start
            for await (source, partial) in group {
                merged.adopt(partial, for: source)
            }
            return merged
        }
        return finished
    }
}

extension ArchiveHarvestLedger {
    /// Takes one outlet's state from the worker that paged it. A cancelled worker leaves the
    /// outlet "loading": it becomes resumable instead.
    public mutating func adopt(_ other: ArchiveHarvestLedger, for source: NewsSource) {
        var status = other.status(source)
        if case .loading = status.state { status.state = status.pagesFetched > 0 ? .hasMore : .idle }
        statuses[source] = status
        seen[source] = other.seen[source] ?? []
    }

    /// Lets a failed outlet be tried again from the page that failed ("Reîncearcă").
    public mutating func resetFailure(_ source: NewsSource) {
        guard case .failed = status(source).state else { return }
        statuses[source]?.state = .idle
    }
}
