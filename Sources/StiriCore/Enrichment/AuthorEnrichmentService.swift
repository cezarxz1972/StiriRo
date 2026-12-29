import Foundation

/// A publication date read from the article page itself.
public struct VerifiedDate: Sendable, Hashable {
    public var date: Date
    public var precision: DatePrecision

    public init(date: Date, precision: DatePrecision) {
        self.date = date
        self.precision = precision
    }
}

/// Complete, prioritized, battery-safe page enrichment for every article that has no
/// journalist's name yet (none, a desk name, or initials only) or no verified publication date
/// (a feed or listing item that printed none): both are read from the same page fetch.
///
/// - **Priority queue:** cards that appear on screen are pushed to the front (`.visible`), so their
///   byline arrives within about a second; everything else fetched by a feed / Latest refresh is
///   swept in the background (`.background`), across all outlets and categories, with no cap
///   on how deep into the feed it goes.
/// - **At most once per URL:** a URL already inspected (found or "none") is recorded in SQLite
///   (`authors.checked`), so it is never fetched again across launches. A network failure is not
///   recorded and retries on a later launch.
/// - **Bounded:** at most `maxConcurrent` (4) pages at once, each with a strict 6 s budget.
/// - **Leaves room for the reader:** a site that rations its pages (`ProTVRequestPacer`) keeps most
///   of them for the archives the person asks for. Pages without room stay queued, the other sites
///   go on, and `nextStart` says when to drain again.
/// - **Zero work while idle:** `pause()` (window minimized, hidden, occluded, Mac asleep, Low
///   Power Mode) cancels in-flight page reads at once and puts them back at the front of the
///   queue; `drain` refuses to start while paused. `resume()` + `drain` pick the queue up again.
///   Cancelling the task running `drain` has the same effect on in-flight reads. Nothing ever
///   sleeps or polls: `drain` returns as soon as the queue is empty.
/// - **Batched write-back:** results are persisted in one transaction per batch (`authors` +
///   search index), then delivered to the UI together, so cards update without a list reset.
public actor AuthorEnrichmentService {
    public enum Priority: Sendable { case visible, background }

    /// Longest queue kept (oldest background items are dropped first).
    public static let queueLimit = 1500

    private let client: any HTTPFetching
    private let store: ArticleStore?
    private let maxConcurrent: Int
    private let perArticleTimeout: Duration
    private let batchSize: Int
    private let flushInterval: Duration
    private var queue: [Article] = []
    private var queued: Set<String> = []
    /// Queued for a card on screen.
    private var visible: Set<String> = []
    private let gate: SiteGate
    /// For stirileprotv.ro.
    private let paced: PacedFetcher
    /// Fetched (or in flight) this session.
    private var attempted: Set<String> = []
    /// When each page was last read, for `enqueueEditCheck`.
    private var lastRead: [String: Date] = [:]
    private var isDraining = false
    private var isPausedFlag = false
    /// Highest epoch passed to `setPaused`, so late pause / resume calls never win over newer ones.
    private var pauseEpoch = 0
    /// The running drain's work (cancelled by `pause()`).
    private var activeDrain: Task<Void, Never>?

    public init(client: any HTTPFetching = HTTPClient(timeout: 6), store: ArticleStore?, maxConcurrent: Int = 4,
                perArticleTimeout: Duration = .seconds(6), batchSize: Int = 8, flushInterval: Duration = .milliseconds(600),
                gate: SiteGate = .shared) {
        self.client = client
        self.gate = gate
        paced = PacedFetcher(client: client, gate: gate)
        self.store = store
        self.maxConcurrent = max(1, maxConcurrent)
        self.perArticleTimeout = perArticleTimeout
        self.batchSize = max(1, batchSize)
        self.flushInterval = flushInterval
    }

    /// No journalist named yet: no byline, a desk byline or initials only.
    public static func needsAuthor(_ article: Article) -> Bool {
        guard let author = article.author else { return true }
        return AuthorNormalizer.isDesk(author) || AuthorNormalizer.isInitials(author)
    }

    /// A byline, a real publication date or the headline itself is still missing.
    public static func needsEnrichment(_ article: Article) -> Bool {
        needsAuthor(article) || !article.hasVerifiedDate || article.isPlaceholderTitle
    }

    /// Queues articles that still need a byline (or date) and were never inspected. `.visible` puts them
    /// at the front (in the given order); `.background` appends them. Returns how many were added
    /// (or moved to the front).
    @discardableResult
    public func enqueue(_ articles: [Article], priority: Priority) async -> Int {
        var seen = Set<String>()
        var candidates = articles.filter { Self.needsEnrichment($0) && !attempted.contains($0.id) && seen.insert($0.id).inserted }
        // A site that asks for slow reading gives bylines only for the cards on screen.
        if priority == .background { candidates.removeAll { queued.contains($0.id) || SiteGate.asksForCrawlDelay($0.url) } }
        guard !candidates.isEmpty else { return 0 }
        let checked = await store?.checkedAuthorIDs(among: candidates.map(\.id)) ?? []
        // State may have moved on during the lookup. A page already read for its byline is read
        // again only when the date is still unknown, or the headline is still the one of its address.
        candidates.removeAll { (checked.contains($0.id) && $0.hasVerifiedDate && !$0.isPlaceholderTitle) || attempted.contains($0.id) }
        switch priority {
        case .visible:
            let ids = Set(candidates.map(\.id))
            queue.removeAll { ids.contains($0.id) }
            queue.insert(contentsOf: candidates, at: 0)
            visible.formUnion(ids)
        case .background:
            candidates.removeAll { queued.contains($0.id) }
            queue.append(contentsOf: candidates)
        }
        queued.formUnion(candidates.map(\.id))
        if queue.count > Self.queueLimit {
            for dropped in queue[Self.queueLimit...] {
                queued.remove(dropped.id)
                visible.remove(dropped.id)
            }
            queue.removeLast(queue.count - Self.queueLimit)
        }
        return candidates.count
    }

    /// How long a page's edit time is trusted before it is read again.
    public static let editCheckInterval: TimeInterval = 15 * 60
    /// Stories older than this are no longer checked for edits.
    public static let editCheckAge: TimeInterval = 24 * 3600

    /// Outlets whose feed says nothing about edits; only the article page does.
    public static func printsEditsOnlyOnPage(_ source: NewsSource) -> Bool {
        [.protv, .observator, .kanald].contains(source)
    }

    /// Latest rows on screen: their pages are read for the outlet's own edit time, each at most
    /// once in `editCheckInterval`. Returns how many were queued.
    @discardableResult
    public func enqueueEditCheck(_ articles: [Article], now: Date = .now) -> Int {
        var seen = Set<String>()
        let due = articles.filter { article in
            Self.printsEditsOnlyOnPage(article.source) && now.timeIntervalSince(article.publishedAt) < Self.editCheckAge
                && !queued.contains(article.id) && seen.insert(article.id).inserted
                && lastRead[article.id].map { now.timeIntervalSince($0) >= Self.editCheckInterval } ?? !attempted.contains(article.id)
        }
        guard !due.isEmpty else { return 0 }
        queue.insert(contentsOf: due, at: 0)
        queued.formUnion(due.map(\.id))
        if lastRead.count > 2000 { lastRead = lastRead.filter { now.timeIntervalSince($0.value) < Self.editCheckAge } }
        return due.count
    }

    /// Queued ids, next first (tests / diagnostics).
    public var pendingIDs: [String] { queue.map(\.id) }
    public var isRunning: Bool { isDraining }
    public var isPaused: Bool { isPausedFlag }
    /// Something is queued (the app restarts a drain only then).
    public var hasPendingWork: Bool { !queue.isEmpty }

    /// When a drain can go on: now, or once a site has room for another page. nil when nothing is
    /// queued, or all of it is on sites that ask for their browser check.
    public func nextStart(now: Date = .now) async -> Date? {
        guard !queue.isEmpty else { return nil }
        let rests = await rests(now: now)
        let earliest = queue.lazy.map { rests.date(for: $0, isVisible: self.visible.contains($0.id)) ?? now }.min()
        return earliest == .distantFuture ? nil : earliest
    }

    private struct Rests {
        var visible: [String: Date]
        var background: [String: Date]
        var isEmpty: Bool { visible.isEmpty && background.isEmpty }

        func date(for article: Article, isVisible: Bool) -> Date? {
            isEmpty ? nil : (isVisible ? visible : background)[SiteGate.site(of: article.url)]
        }
    }

    private func rests(now: Date = .now) async -> Rests {
        Rests(visible: await gate.resting(as: .visible, now: now), background: await gate.resting(as: .background, now: now))
    }

    /// Takes the first queued article whose site has room for a page.
    private func takeNext() async -> Article? {
        guard !queue.isEmpty else { return nil }
        let rests = await rests()
        guard !isPausedFlag, !Task.isCancelled,
              let index = queue.firstIndex(where: { rests.date(for: $0, isVisible: visible.contains($0.id)) == nil }) else { return nil }
        let article = queue.remove(at: index)
        queued.remove(article.id)
        attempted.insert(article.id)
        lastRead[article.id] = .now
        if ProTVEndpointClass.isCounted(article.url), await !gate.pacer(for: article.url, as: urgency(article)).claim(as: urgency(article)) {
            // Someone else took that page meanwhile.
            requeue(article)
            return nil
        }
        return article
    }

    private func urgency(_ article: Article) -> ProTVRequestPacer.Urgency { visible.contains(article.id) ? .visible : .background }

    /// Stops all work now: in-flight page reads are cancelled (and re-queued at the front) and
    /// no drain starts until `resume()`.
    public func pause() { setPaused(true, epoch: pauseEpoch + 1) }

    /// Allows `drain` again (it does not start one by itself).
    public func resume() { setPaused(false, epoch: pauseEpoch + 1) }

    /// Ordered pause / resume: a call with an epoch older than the newest one seen is ignored,
    /// so a pause and a resume sent from different tasks can never land in the wrong order.
    public func setPaused(_ paused: Bool, epoch: Int) {
        guard epoch >= pauseEpoch else { return }
        pauseEpoch = epoch
        isPausedFlag = paused
        if paused { activeDrain?.cancel() }
    }

    /// Works through the queue (including items added while it runs) until it is empty or only holds
    /// pages their sites have no room for (`nextStart`), the service is paused or the calling task is cancelled. Only one drain runs at a time: a second
    /// call waits for the running one, then returns (the running one picks up the new items).
    /// `onBatch` receives id → byline for every batch. Never sleeps or polls.
    public func drain(onBatch: @escaping @Sendable ([String: String]) async -> Void,
                      onDates: @escaping @Sendable ([String: VerifiedDate?]) async -> Void = { _ in },
                      onEdits: @escaping @Sendable ([String: Date]) async -> Void = { _ in },
                      onImages: @escaping @Sendable ([String: URL]) async -> Void = { _ in },
                      onHeadlines: @escaping @Sendable ([Article]) async -> Void = { _ in }) async {
        if let running = activeDrain {
            await running.value
            return
        }
        guard !isPausedFlag, !Task.isCancelled, !queue.isEmpty else { return }
        isDraining = true
        let work = Task { await self.runDrain(onBatch: onBatch, onDates: onDates, onEdits: onEdits, onImages: onImages, onHeadlines: onHeadlines) }
        activeDrain = work
        await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private func runDrain(onBatch: @escaping @Sendable ([String: String]) async -> Void,
                          onDates: @escaping @Sendable ([String: VerifiedDate?]) async -> Void,
                          onEdits: @escaping @Sendable ([String: Date]) async -> Void,
                          onImages: @escaping @Sendable ([String: URL]) async -> Void,
                          onHeadlines: @escaping @Sendable ([Article]) async -> Void) async {
        defer {
            // Cleared on the actor before the work task completes, so a waiting caller always
            // sees the drain finished.
            isDraining = false
            activeDrain = nil
        }
        repeat {
            await drainOnce(onBatch: onBatch, onDates: onDates, onEdits: onEdits, onImages: onImages, onHeadlines: onHeadlines)
            // Items queued while the last batch was being written are picked up here.
            guard !Task.isCancelled, !isPausedFlag, let next = await nextStart(), next <= .now else { return }
        } while true
    }

    private func drainOnce(onBatch: @escaping @Sendable ([String: String]) async -> Void,
                           onDates: @escaping @Sendable ([String: VerifiedDate?]) async -> Void,
                          onEdits: @escaping @Sendable ([String: Date]) async -> Void,
                          onImages: @escaping @Sendable ([String: URL]) async -> Void,
                          onHeadlines: @escaping @Sendable ([Article]) async -> Void) async {
        let client = client, paced = paced, timeout = perArticleTimeout
        var pending: [PageFacts] = []
        var lastFlush = ContinuousClock.now
        await withTaskGroup(of: (Article, PageFacts?, isPaused: Bool).self) { group in
            var running = 0
            func start(_ article: Article) {
                running += 1
                let urgency = urgency(article)
                group.addTask {
                    var data: Data?
                    if ProTVEndpointClass.isCounted(article.url) {
                        do {
                            data = try await paced.inTurn(article.url, as: urgency, isPaid: true) { try await client.data(from: article.url, within: timeout) }
                        } catch HTTPClient.HTTPError.paused {
                            return (article, nil, isPaused: true)
                        } catch {}
                    } else if !Task.isCancelled {
                        data = await withTimeout(timeout) { try? await client.data(from: article.url) } ?? nil
                    }
                    guard let data, !data.isEmpty, !Task.isCancelled else { return (article, nil, isPaused: false) }
                    let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                    let metadata = PageMetadataParser.parse(html: html, url: article.url)
                    let applied = ArticleHydrator.apply(metadata, to: article)
                    return (article, PageFacts(article: applied, author: AuthorNormalizer.normalize(metadata.author),
                                               dateChanged: applied.publishedAt != article.publishedAt
                                                   || applied.effectiveDatePrecision != article.effectiveDatePrecision,
                                               foundEdit: applied.outletUpdatedAt != article.outletUpdatedAt ? applied.outletUpdatedAt : nil,
                                               foundImage: article.imageURL == nil ? applied.imageURL : nil,
                                               foundHeadline: article.isPlaceholderTitle && !applied.isPlaceholderTitle), isPaused: false)
                }
            }
            while !Task.isCancelled && !isPausedFlag {
                while running < maxConcurrent, let article = await takeNext() { start(article) }
                guard running > 0, let next = await group.next() else { break }
                let (article, result, isPaused) = next
                running -= 1
                if let result {
                    pending.append(result)
                    visible.remove(article.id)
                } else if isPaused || Task.isCancelled || isPausedFlag {
                    // Paused mid-fetch: read it first when resumed. The same when its site asked for a
                    // pause: `nextStart` says when that is over.
                    requeue(article)
                } else {
                    visible.remove(article.id)
                }
                let due = lastFlush.duration(to: .now) >= flushInterval
                if pending.count >= batchSize || (running == 0 && queue.isEmpty) || (due && !pending.isEmpty) {
                    await flush(&pending, onBatch: onBatch, onDates: onDates, onEdits: onEdits, onImages: onImages, onHeadlines: onHeadlines)
                    lastFlush = .now
                }
            }
            group.cancelAll()
            for await (article, result, _) in group {
                if let result { pending.append(result) } else { requeue(article) }
            }
        }
        await flush(&pending, onBatch: onBatch, onDates: onDates, onEdits: onEdits, onImages: onImages, onHeadlines: onHeadlines)
    }

    /// A read interrupted by a pause goes back to the front of the queue (never lost).
    private func requeue(_ article: Article) {
        attempted.remove(article.id)
        lastRead[article.id] = nil
        guard !queued.contains(article.id) else { return }
        queue.insert(article, at: 0)
        queued.insert(article.id)
    }

    /// One page read: the article with its facts applied, and the page's own byline (nil = none).
    struct PageFacts: Sendable {
        var article: Article
        var author: String?
        var dateChanged = false
        /// The outlet's own edit time, when the page gave a newer one.
        var foundEdit: Date?
        /// The page's image, for a row that had none.
        var foundImage: URL?
        /// The page's headline took the place of the one made from the address.
        var foundHeadline = false
    }

    /// Persists a batch atomically (bylines, verified dates, search index, feed cache), then
    /// hands what was found to the UI in one update each.
    private func flush(_ pending: inout [PageFacts], onBatch: @Sendable ([String: String]) async -> Void,
                       onDates: @Sendable ([String: VerifiedDate?]) async -> Void,
                       onEdits: @Sendable ([String: Date]) async -> Void,
                       onImages: @Sendable ([String: URL]) async -> Void,
                       onHeadlines: @Sendable ([Article]) async -> Void) async {
        guard !pending.isEmpty else { return }
        let batch = pending
        pending = []
        let found: [String: String]
        if let store {
            found = await store.storeHydrated(batch.map(\.article),
                                              pageAuthors: Dictionary(batch.map { ($0.article.id, $0.author) }, uniquingKeysWith: { a, _ in a }))
        } else {
            found = Dictionary(batch.compactMap { facts in facts.author.map { (facts.article.id, $0) } }, uniquingKeysWith: { a, _ in a })
        }
        // Dates newly verified, and nil for pages read that print none (stop "Se verifică data…").
        let dates = Dictionary(batch.compactMap { facts -> (String, VerifiedDate?)? in
            if !facts.article.hasVerifiedDate { return (facts.article.id, nil) }
            guard facts.dateChanged else { return nil }
            return (facts.article.id, VerifiedDate(date: facts.article.publishedAt, precision: facts.article.effectiveDatePrecision))
        }, uniquingKeysWith: { a, _ in a })
        if !found.isEmpty { await onBatch(found) }
        if !dates.isEmpty { await onDates(dates) }
        let edits = Dictionary(batch.compactMap { facts in facts.foundEdit.map { (facts.article.id, $0) } }, uniquingKeysWith: { a, _ in a })
        if !edits.isEmpty { await onEdits(edits) }
        let images = Dictionary(batch.compactMap { facts in facts.foundImage.map { (facts.article.id, $0) } }, uniquingKeysWith: { a, _ in a })
        if !images.isEmpty { await onImages(images) }
        let headlines = batch.filter(\.foundHeadline).map(\.article)
        if !headlines.isEmpty { await onHeadlines(headlines) }
    }

    /// Reader / extraction write-back: the page was read, so the URL never needs a fetch again.
    public func record(_ author: String?, for article: Article) async {
        attempted.insert(article.id)
        visible.remove(article.id)
        if queued.remove(article.id) != nil { queue.removeAll { $0.id == article.id } }
        await store?.recordAuthor(author, for: article)
    }
}
