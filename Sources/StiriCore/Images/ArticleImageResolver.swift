import Foundation

/// Finds a thumbnail for articles whose feed gave none, or whose thumbnail no longer loads, by
/// reading the page's `og:image` (`ThumbnailExtractor.pageImage`). Only runs for cards on screen;
/// pages already read for a byline hand their image over (`record`), so nothing is fetched twice.
/// A page without a usable photo is remembered for hours, a failed download for two minutes.
public actor ArticleImageResolver {
    public static let shared = ArticleImageResolver()

    private let client: any HTTPFetching
    private var resolved: [URL: URL] = [:]
    private var misses = NegativeCache<URL>()
    private var inFlight: [URL: Task<Result, Never>] = [:]
    private let capacity = 400

    private enum Result: Sendable {
        case found(URL)
        case none
        case failed(permanent: Bool)
        case cancelled
    }

    public init(client: any HTTPFetching = HTTPClient(timeout: 10)) {
        self.client = client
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
            let client = client
            task = Task<Result, Never> {
                do {
                    let data = try await client.data(from: articleURL)
                    let html = String(decoding: data.prefix(300_000), as: UTF8.self)
                    return ThumbnailExtractor.pageImage(html: html, baseURL: articleURL).map(Result.found) ?? .none
                } catch {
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
    public func retryFailed() { misses.removeAll() }

    /// `og:image` or `twitter:image` of a page.
    public static func openGraphImage(in html: String, baseURL: URL) -> URL? {
        ThumbnailExtractor.pageImage(html: html, baseURL: baseURL)
    }
}
