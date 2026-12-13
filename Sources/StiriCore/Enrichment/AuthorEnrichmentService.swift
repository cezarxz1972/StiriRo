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
///   Cancelling the task running `drain` pauses everything at once (window hidden, minimized,
///   Low Power Mode); the queue is kept and `drain` resumes it.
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
    /// Fetched (or in flight) this session.
    private var attempted: Set<String> = []
    private var isDraining = false

    public init(client: any HTTPFetching = HTTPClient(timeout: 6), store: ArticleStore?, maxConcurrent: Int = 4,
                perArticleTimeout: Duration = .seconds(6), batchSize: Int = 8, flushInterval: Duration = .milliseconds(600)) {
        self.client = client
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

    /// A byline or a real publication date is still missing.
    public static func needsEnrichment(_ article: Article) -> Bool {
        needsAuthor(article) || !article.hasVerifiedDate
    }

    /// Queues articles that still need a byline (or date) and were never inspected. `.visible` puts them
    /// at the front (in the given order); `.background` appends them. Returns how many were added
    /// (or moved to the front).
    @discardableResult
    public func enqueue(_ articles: [Article], priority: Priority) async -> Int {
        var seen = Set<String>()
        var candidates = articles.filter { Self.needsEnrichment($0) && !attempted.contains($0.id) && seen.insert($0.id).inserted }
        if priority == .background { candidates.removeAll { queued.contains($0.id) } }
        guard !candidates.isEmpty else { return 0 }
        let checked = await store?.checkedAuthorIDs(among: candidates.map(\.id)) ?? []
        // State may have moved on during the lookup. A page already read for its byline is read
        // again only when the date is still unknown.
        candidates.removeAll { (checked.contains($0.id) && $0.hasVerifiedDate) || attempted.contains($0.id) }
        switch priority {
        case .visible:
            let ids = Set(candidates.map(\.id))
            queue.removeAll { ids.contains($0.id) }
            queue.insert(contentsOf: candidates, at: 0)
        case .background:
            candidates.removeAll { queued.contains($0.id) }
            queue.append(contentsOf: candidates)
        }
        queued.formUnion(candidates.map(\.id))
        if queue.count > Self.queueLimit {
            for dropped in queue[Self.queueLimit...] { queued.remove(dropped.id) }
            queue.removeLast(queue.count - Self.queueLimit)
        }
        return candidates.count
    }

    /// Queued ids, next first (tests / diagnostics).
    public var pendingIDs: [String] { queue.map(\.id) }
    public var isRunning: Bool { isDraining }

    /// Works through the queue (including items added while it runs) until it is empty or the
    /// calling task is cancelled. Only one drain runs at a time; a second call returns at once
    /// (the running one picks up the new items). `onBatch` receives id → byline for every batch.
    public func drain(onBatch: @escaping @Sendable ([String: String]) async -> Void,
                      onDates: @escaping @Sendable ([String: VerifiedDate?]) async -> Void = { _ in }) async {
        guard !isDraining else { return }
        isDraining = true
        defer { isDraining = false }
        let client = client, timeout = perArticleTimeout
        var pending: [PageFacts] = []
        var lastFlush = ContinuousClock.now
        await withTaskGroup(of: (Article, PageFacts?).self) { group in
            var running = 0
            func startNext() -> Bool {
                guard running < maxConcurrent, !queue.isEmpty else { return false }
                let article = queue.removeFirst()
                queued.remove(article.id)
                attempted.insert(article.id)
                running += 1
                group.addTask {
                    guard !Task.isCancelled else { return (article, nil) }
                    let data = await withTimeout(timeout) { try? await client.data(from: article.url) }
                    guard let data = data ?? nil, !data.isEmpty, !Task.isCancelled else { return (article, nil) }
                    let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                    let metadata = PageMetadataParser.parse(html: html, url: article.url)
                    let applied = ArticleHydrator.apply(metadata, to: article)
                    return (article, PageFacts(article: applied, author: AuthorNormalizer.normalize(metadata.author),
                                               dateChanged: applied.publishedAt != article.publishedAt
                                                   || applied.effectiveDatePrecision != article.effectiveDatePrecision))
                }
                return true
            }
            while !Task.isCancelled {
                while startNext() {}
                guard running > 0, let next = await group.next() else { break }
                let (article, result) = next
                running -= 1
                if let result {
                    pending.append(result)
                } else if Task.isCancelled {
                    // Paused mid-fetch: try again when resumed.
                    attempted.remove(article.id)
                }
                let due = lastFlush.duration(to: .now) >= flushInterval
                if pending.count >= batchSize || (running == 0 && queue.isEmpty) || (due && !pending.isEmpty) {
                    await flush(&pending, onBatch: onBatch, onDates: onDates)
                    lastFlush = .now
                }
            }
            group.cancelAll()
            for await (article, result) in group {
                if let result { pending.append(result) } else { attempted.remove(article.id) }
            }
        }
        await flush(&pending, onBatch: onBatch, onDates: onDates)
    }

    /// One page read: the article with its facts applied, and the page's own byline (nil = none).
    struct PageFacts: Sendable {
        var article: Article
        var author: String?
        var dateChanged = false
    }

    /// Persists a batch atomically (bylines, verified dates, search index, feed cache), then
    /// hands what was found to the UI in one update each.
    private func flush(_ pending: inout [PageFacts], onBatch: @Sendable ([String: String]) async -> Void,
                       onDates: @Sendable ([String: VerifiedDate?]) async -> Void) async {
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
    }

    /// Reader / extraction write-back: the page was read, so the URL never needs a fetch again.
    public func record(_ author: String?, for article: Article) async {
        attempted.insert(article.id)
        if queued.remove(article.id) != nil { queue.removeAll { $0.id == article.id } }
        await store?.recordAuthor(author, for: article)
    }
}
