import Foundation

/// Where one outlet stands in a multi-page archive search.
public enum SourceHarvestState: Sendable, Equatable {
    case idle
    case loading
    /// Last page was full: more pages exist ("+ mai multe pagini").
    case hasMore
    /// The outlet ran out of results ("✓ complet").
    case complete
    /// Read as far as possible, which is not all there is: why.
    case limited(String)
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
    /// Next page to request (counted over all of the outlet's listings).
    public var nextPage = 1
    /// Where exactly the outlet's archive continues.
    public var cursor = ArchiveCursor()
    /// What is being read now ("pagina 4", "arhiva mar – iun 2022").
    public var note: String?
    /// The outlet's own lists rest until then (`ArchiveStep.limitedUntil`): what was found came from
    /// elsewhere, and the rest can be read afterwards. A fixed moment, which nothing asked for
    /// meanwhile moves.
    public var limitedUntil: Date?
    /// Years in which a reporter's own page lists nothing.
    public var gaps: [ArchiveGap] = []

    public init() {}

    public var canContinue: Bool {
        switch state {
        case .hasMore, .idle, .failed: true
        case .loading, .complete, .limited: false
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
    public mutating func record(_ source: NewsSource, page: Int, articles: [Article]?, failure: String = "Indisponibil") -> [Article] {
        guard let articles else {
            // The same page is retried next time.
            var status = statuses[source] ?? SourceHarvestStatus()
            status.state = .failed(failure)
            status.nextPage = page
            statuses[source] = status
            return []
        }
        let known = seen[source] ?? []
        // An empty page, a short page, or a page that only repeats earlier results (outlets that
        // answer any page number past the end with their last page) means the outlet is done.
        let isLast = articles.count < ArchiveSearchProvider.fullPageThreshold(for: source) || articles.allSatisfy { known.contains($0.id) }
        return add(articles, from: source, state: isLast ? .complete : .hasMore, nextPage: page + 1)
    }

    /// Records one step of the outlet's archive; returns only articles not seen before from it.
    public mutating func record(_ source: NewsSource, step: ArchiveStep) -> [Article] {
        let page = statuses[source]?.nextPage ?? 1
        statuses[source, default: SourceHarvestStatus()].cursor = step.cursor
        statuses[source]?.note = step.note
        statuses[source]?.limitedUntil = step.limitedUntil
        statuses[source]?.gaps = step.gaps
        guard let articles = step.articles, step.didRead else {
            statuses[source]?.state = step.state
            return []
        }
        return add(articles, from: source, state: step.state, nextPage: step.isFree ? page : page + 1, isPage: !step.isFree)
    }

    private mutating func add(_ articles: [Article], from source: NewsSource, state: SourceHarvestState, nextPage: Int, isPage: Bool = true) -> [Article] {
        var status = statuses[source] ?? SourceHarvestStatus()
        var known = seen[source] ?? []
        let fresh = articles.filter { known.insert($0.id).inserted }
        seen[source] = known
        if isPage { status.pagesFetched += 1 }
        status.resultCount += fresh.count
        status.nextPage = nextPage
        status.state = state
        statuses[source] = status
        return fresh
    }

    public var totalResults: Int { statuses.values.reduce(0) { $0 + $1.resultCount } }
    public var isFinished: Bool { statuses.values.allSatisfy { if case .loading = $0.state { false } else { true } } }
}

extension ArchiveSearchService {
    /// Steps a deep search of Știrile ProTV takes at most. Its routes know themselves how much of them
    /// is worth reading (`ArchiveRoute.allowance`), so it nearly always ends before.
    static let mostSteps = 30
    /// Shown next to an outlet that did not answer in time or asked us to slow down.
    static let noAnswer = "Sursa nu a răspuns (timp depășit sau limită de cereri)"
    /// Reads every outlet's archive concurrently (pages in order within an outlet), reporting each
    /// page through `onUpdate` as it lands. An outlet stops early once it runs out; cancelling the
    /// calling task stops everything in flight. Returns the final ledger.
    ///
    /// - Parameters:
    ///   - sources: in the order they matter; the first ones start first.
    ///   - ledger: earlier progress to continue from (deep search after the first pages, older
    ///     pages, retry).
    ///   - maxPages: pages to fetch per outlet in this call.
    ///   - deep: also read what a quick search leaves out (sitemaps of past years, stories that
    ///     only mention a journalist); see `ArchivePlanner`.
    public func harvest(
        _ query: SearchQuery, sources: [NewsSource], ledger: ArchiveHarvestLedger? = nil, maxPages: Int, deep: Bool = false,
        hints: ArchiveHints = ArchiveHints(), now: Date = .now, onUpdate: @escaping @Sendable (ArchiveHarvestUpdate) async -> Void
    ) async -> ArchiveHarvestLedger {
        var ledger = ledger ?? ArchiveHarvestLedger(sources: sources)
        guard !query.isEmpty, maxPages > 0 else { return ledger }
        let targets = sources.filter { ledger.status($0).canContinue }
        for source in targets { ledger.begin(source) }
        let start = ledger
        let finished = await withTaskGroup(of: (NewsSource, ArchiveHarvestLedger).self) { group in
            for source in targets {
                group.addTask {
                    var local = start, pages = 0
                    let isExtended = start.status(source).cursor.extensions > 0
                    // Several years of a reporter side by side need a few pages each.
                    let years = query.mode == .author ? ArchivePlanner.stretches(of: query.period, now: now).count : 1
                    let maxPages = !deep || isExtended ? maxPages : query.mode == .author ? max(maxPages, min(Self.mostSteps, years * 4)) : source == .protv ? max(maxPages, Self.mostSteps) : maxPages
                    while pages < maxPages, !Task.isCancelled {
                        // What a search reads by itself is what the person waits for. Older stories asked
                        // for afterwards leave pages of stirileprotv.ro for the next search.
                        let urgency: ProTVRequestPacer.Urgency = pages == 0 ? .first : isExtended ? .further : .search
                        @Sendable func read(from cursor: ArchiveCursor) async -> ArchiveStep {
                            await ProTVRequestPacer.$urgency.withValue(urgency) {
                                await self.step(source: source, query: query, cursor: cursor, deep: deep, hints: hints, now: now)
                            }
                        }
                        var step = await read(from: local.status(source).cursor)
                        // One slow answer does not end a long reading. Where an outlet has several ways
                        // in, the second try takes the next one.
                        if step.state == .failed(Self.noAnswer), pages > 0 || source == .protv, !Task.isCancelled {
                            try? await Task.sleep(for: .seconds(2))
                            step = await read(from: step.cursor)
                        }
                        if Task.isCancelled { break }
                        // What was on this Mac already is no page.
                        if !step.isFree { pages += 1 }
                        let fresh = local.record(source, step: step)
                        var status = local.status(source)
                        let more = status.state == .hasMore && step.didRead && pages < maxPages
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

    /// A finished outlet may have more to say once the search goes deeper.
    public mutating func reopen(_ sources: [NewsSource]) {
        for source in sources where status(source).state == .complete { statuses[source]?.state = .hasMore }
    }

    /// "Încarcă articole mai vechi": past what a search reads by itself.
    public mutating func goFurther(_ sources: [NewsSource]) {
        for source in sources { statuses[source]?.cursor.goFurther() }
    }

    /// Lets a failed outlet be tried again from the page that failed ("Reîncearcă").
    public mutating func resetFailure(_ source: NewsSource) {
        guard case .failed = status(source).state else { return }
        statuses[source]?.state = .idle
    }
}
