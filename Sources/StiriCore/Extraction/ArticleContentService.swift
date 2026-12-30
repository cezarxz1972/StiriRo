import Foundation

/// Fetches and extracts article pages off the main thread, with a local cache.
public actor ArticleContentService {
    private let client: HTTPClient
    private let store: ArticleStore?
    /// „Deschide link în Reader": arbitrary sites, strict 10 s limit, Safari User-Agent.
    private let externalClient: any HTTPFetching
    /// Reads the saved copy of a story the site no longer has.
    private let wayback: WaybackService

    public init(client: HTTPClient = HTTPClient(timeout: 20, isHurried: true), externalClient: (any HTTPFetching)? = nil, wayback: WaybackService = WaybackService(),
                store: ArticleStore?) {
        self.client = client
        self.store = store
        self.wayback = wayback
        self.externalClient = externalClient ?? HTTPClient(timeout: ExternalPage.timeout)
    }

    public func content(for article: Article) async throws -> ExtractedArticle {
        let cached = await store?.extracted(id: article.id).flatMap { $0.method == .feedSummary ? nil : $0 }
        if let cached, cached.isCurrentFormat {
            await store?.recordPageImage(cached.leadImageURL, for: article.id)
            return cached
        }
        let html: String
        do {
            let data = try await client.getData(article.url)
            html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            if article.source == .protv, ProTVRecovery.isElsewhere(html) { throw HTTPClient.HTTPError.status(404) }
        } catch {
            // Offline: a copy from an older extractor or a restored backup is still readable.
            if let cached, !Task.isCancelled { return cached }
            // The site dropped it: the copy it was found by.
            if let copy = article.archivedCopyURL, HTTPClient.isGone(error), !Task.isCancelled { return try await savedCopy(copy, of: article) }
            throw error
        }
        try Task.checkCancellation()
        var extracted = ArticleExtractor.extract(
            html: html,
            url: article.url,
            fallbackTitle: article.title,
            fallbackSummary: article.summary
        )
        // The page no longer gives its text (paywall, removed): keep the full copy we have.
        if extracted.method == .feedSummary, let cached { return cached }
        let pageImage = extracted.leadImageURL
        if extracted.leadImageURL == nil { extracted.leadImageURL = article.imageURL }
        if extracted.title.isEmpty { extracted.title = article.title }
        if extracted.method != .feedSummary {
            // Found by its address alone: the page that was just read has its headline, summary and picture.
            let article = article.isPlaceholderTitle ? ArticleHydrator.apply(PageMetadataParser.parse(html: html, url: article.url), to: article) : article
            await store?.storeExtracted(extracted, for: article)
            // Single source of truth for bylines and dates: whatever the page names (or "none")
            // and its own publication date are stored and indexed at once (search index, feed
            // cache, bylines), whether the article was opened, pre-fetched or copied.
            await store?.recordPageFacts(for: article, publishedAt: extracted.verifiedDate, author: extracted.author)
            await store?.recordPageImage(pageImage, for: article.id)
        }
        return extracted
    }

    private func savedCopy(_ url: URL, of article: Article) async throws -> ExtractedArticle {
        guard let snapshot = WaybackSnapshot(copyURL: url) else { throw WaybackService.Failure.invalidResponse }
        var extracted = try await wayback.archivedContent(of: snapshot, article: article)
        extracted.archivedCopyURL = url
        let article = article.isPlaceholderTitle && extracted.title.count >= 8 && extracted.title != article.title
            ? article.headlined(extracted.title, summary: article.summary, isSlugStub: false) : article
        await store?.storeExtracted(extracted, for: article)
        return extracted
    }

    /// A cached body older than this is fetched again when a recent article is reopened, so
    /// newsroom edits to the text are caught ("ACTUALIZAT", full text diff).
    public static let bodyRefreshAge: TimeInterval = 20 * 60
    /// Only articles this recent (or saved ones) are re-checked; older text rarely changes.
    public static let bodyRefreshWindow: TimeInterval = 3 * 24 * 3600

    /// Whether `content(for:)` served a cache that is worth re-checking now.
    public static func shouldRefresh(extractedAt: Date?, publishedAt: Date, isSaved: Bool, now: Date = .now) -> Bool {
        guard let extractedAt else { return false }
        guard now.timeIntervalSince(extractedAt) >= bodyRefreshAge else { return false }
        return isSaved || now.timeIntervalSince(publishedAt) <= bodyRefreshWindow
    }

    /// User-initiated only (the Reader just opened the article): re-fetches a stale cached body
    /// once, stores it (archiving the prior text when it changed meaningfully) and returns the
    /// new extraction, or nil when neither text nor video changed or the refresh is not due.
    public func refreshIfStale(_ article: Article, isSaved: Bool = false, now: Date = .now) async -> ExtractedArticle? {
        guard let store,
              Self.shouldRefresh(extractedAt: await store.extractedDate(id: article.id), publishedAt: article.publishedAt,
                                 isSaved: isSaved, now: now),
              let previous = await store.extracted(id: article.id) else { return nil }
        guard let data = try? await client.getData(article.url), !Task.isCancelled else { return nil }
        let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        var extracted = ArticleExtractor.extract(html: html, url: article.url, fallbackTitle: article.title, fallbackSummary: article.summary)
        guard extracted.method != .feedSummary else { return nil }
        await store.recordPageImage(extracted.leadImageURL, for: article.id)
        if extracted.leadImageURL == nil { extracted.leadImageURL = previous.leadImageURL ?? article.imageURL }
        if extracted.title.isEmpty { extracted.title = previous.title }
        await store.storeExtracted(extracted, for: article, now: now)
        return Self.isWorthShowing(extracted, over: previous) ? extracted : nil
    }

    /// Whether a re-fetched page changes what the Reader shows: its text, or its main video
    /// (newsrooms often publish the text first and attach the report later).
    static func isWorthShowing(_ new: ExtractedArticle, over previous: ExtractedArticle) -> Bool {
        new.blocks != previous.blocks || new.video?.url != previous.video?.url || isAnotherPicture(new.leadImageURL, previous.leadImageURL)
    }

    private static func isAnotherPicture(_ new: URL?, _ previous: URL?) -> Bool {
        guard let new else { return false }
        return previous.map { !ImageIdentity.same(new, $0) } ?? true
    }

    // MARK: Any link in the Reader (⇧⌘O)

    /// Fetches any web page (at most `ExternalPage.timeout` seconds) and runs it through the
    /// same extraction as the outlets: clean blocks, byline (`AuthorExtractor`), publication date.
    /// The body is cached so the Reader, ⌘F and quotes work at once and the page reopens offline;
    /// it reaches Salvate only through `ArticleStore.saveExternal`. When the site cannot be
    /// reached, a copy cached earlier is served instead.
    public func openExternal(_ url: URL, now: Date = .now) async throws -> ExternalPage {
        let id = ExternalURL.articleID(for: url)
        let data: Data
        do {
            data = try await Self.withTimeout(ExternalPage.timeout) { [externalClient] in
                try await externalClient.data(from: url)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let cached = await store?.extracted(id: id), ExternalArticle.isReadable(cached) {
                return ExternalPage(article: ExternalArticle.make(url: url, extracted: cached, now: now), content: cached)
            }
            throw error is ExternalPage.Failure ? error : ExternalPage.Failure.unreachable(error.localizedDescription)
        }
        try Task.checkCancellation()
        let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let extracted = ArticleExtractor.extract(html: html, url: url)
        guard ExternalArticle.isReadable(extracted) else { throw ExternalPage.Failure.notReadable }
        let article = ExternalArticle.make(url: url, extracted: extracted, now: now)
        await store?.storeExtracted(extracted, for: article, now: now)
        return ExternalPage(article: article, content: extracted)
    }

    /// Runs `work`, throwing `ExternalPage.Failure.timedOut` once `seconds` pass.
    static func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw ExternalPage.Failure.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }
}

/// A page opened from an arbitrary link, ready for the Reader.
public struct ExternalPage: Sendable {
    public static let timeout: TimeInterval = 10

    public let article: Article
    public let content: ExtractedArticle

    public enum Failure: Error, LocalizedError, Equatable {
        case invalidURL
        case timedOut
        case unreachable(String)
        case notReadable

        public var errorDescription: String? {
            switch self {
            case .invalidURL: "Linkul nu este o adresă web validă (http:// sau https://)."
            case .timedOut: "Pagina nu a răspuns în \(Int(ExternalPage.timeout)) secunde."
            case .unreachable(let reason): "Pagina nu a putut fi încărcată. \(reason)"
            case .notReadable: "Pagina nu pare să conțină un articol care poate fi citit în Reader."
            }
        }
    }
}
