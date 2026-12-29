import Foundation

/// Finds a thumbnail for articles whose feed gave none, or whose thumbnail no longer loads, by
/// reading the page's `og:image` (`ThumbnailExtractor.pageImage`). Only runs for cards on screen;
/// pages already read for a byline hand their image over (`record`), so nothing is fetched twice.
/// A page without a usable photo is remembered for hours, a failed download for two minutes.
public actor ArticleImageResolver {
    public static let shared = ArticleImageResolver()

    private let client: any HTTPFetching
    /// For stirileprotv.ro, which rations its pages.
    private let paced: PacedFetcher
    private var resolved: [URL: URL] = [:]
    private var misses = NegativeCache<URL>()
    private var inFlight: [URL: Task<Result, Never>] = [:]
    private let capacity = 400
    /// A site that refuses or does not answer is left alone, instead of being asked once per card.
    private var breaker = ArticleImageResolver.makeBreaker()
    private static func makeBreaker() -> SourceCircuitBreaker {
        SourceCircuitBreaker(threshold: 3, baseCooldown: 2 * 60, maxCooldown: 30 * 60)
    }

    private enum Result: Sendable {
        case found(URL)
        case none
        case failed(permanent: Bool)
        /// Not asked, or stopped: the card asks again next time.
        case cancelled
    }

    public init(client: any HTTPFetching = HTTPClient(timeout: 10), gate: SiteGate = .shared) {
        self.client = client
        paced = PacedFetcher(client: client, gate: gate, urgency: .visible)
    }

    /// - Parameter failed: a thumbnail that did not load; the page's image is returned only when
    ///   it is a different one.
    public func imageURL(forArticle articleURL: URL, replacing failed: URL? = nil) async -> URL? {
        if let known = resolved[articleURL] { return known == failed ? nil : known }
        guard !misses.contains(articleURL) else { return nil }
        let task: Task<Result, Never>
        if let running = inFlight[articleURL] {
            task = running
        } else {
            let client = client, paced = paced, breaker = breaker, host = SourceCircuitBreaker.key(articleURL)
            task = Task<Result, Never> {
                guard await breaker.blockedUntil(host) == nil else { return .failed(permanent: false) }
                do {
                    // On stirileprotv.ro a picture never takes the last pages from the archive being read,
                    // and does not wait for its turn: the card asks again next time.
                    let data = PacedFetcher.isSlow(articleURL) ? try await paced.inTurn(articleURL, patience: 0) { try await client.data(from: articleURL) }
                        : try await client.data(from: articleURL)
                    await breaker.recordSuccess(host)
                    let html = String(decoding: data.prefix(300_000), as: UTF8.self)
                    return ThumbnailExtractor.pageImage(html: html, baseURL: articleURL).map(Result.found) ?? .none
                } catch is ProTVRequestPacer.Impatient {
                    return .cancelled
                } catch HTTPClient.HTTPError.paused {
                    return .cancelled
                } catch {
                    if HTTPClient.isRefusal(error) {
                        await breaker.recordFailure(host)
                        return .failed(permanent: false)
                    }
                    let kind = FetchFailureKind(error)
                    return kind == .cancelled ? .cancelled : .failed(permanent: kind == .permanent)
                }
            }
            inFlight[articleURL] = task
        }
        let result = await task.value
        inFlight[articleURL] = nil
        switch result {
        case .found(let url):
            remember(url, for: articleURL)
            return url == failed ? nil : url
        case .none:
            misses.insert(articleURL, permanent: true)
        case .failed(let permanent):
            misses.insert(articleURL, permanent: permanent)
        case .cancelled:
            break
        }
        return nil
    }

    /// The image of a page read for another reason (byline and date enrichment).
    public func record(_ imageURL: URL?, forArticle articleURL: URL) {
        if let imageURL { remember(imageURL, for: articleURL) } else { misses.insert(articleURL, permanent: true) }
    }

    private func remember(_ url: URL, for articleURL: URL) {
        if resolved.count >= capacity { resolved.removeAll(keepingCapacity: true) }
        resolved[articleURL] = url
        misses.remove(articleURL)
    }

    /// ⌘R: pages that failed are read again when their card is on screen.
    public func retryFailed() {
        misses.removeAll()
        breaker = Self.makeBreaker()
    }

    /// `og:image` or `twitter:image` of a page.
    public static func openGraphImage(in html: String, baseURL: URL) -> URL? {
        ThumbnailExtractor.pageImage(html: html, baseURL: baseURL)
    }
}
