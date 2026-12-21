import Observation
import StiriCore

/// Loads the clean article body for the reader.
@Observable
@MainActor
final class ReaderModel {
    enum Phase: Equatable {
        case loading
        case loaded(ExtractedArticle)
        case failed(String)
    }

    let article: Article
    private(set) var phase: Phase = .loading
    /// Editorial quotes of the loaded body (computed once per extraction, locally).
    private(set) var quotes: [ExtractedQuote] = []
    /// Headline / body edits known for this URL ("ACTUALIZAT"); refreshed after a re-check.
    private(set) var revision: RevisionSnapshot?
    /// Last vertical scroll offset, so a reader tab comes back exactly where it was left.
    /// Not observed: written on every scroll frame without re-rendering anything.
    @ObservationIgnored var scrollOffset: Double = 0

    init(article: Article) {
        self.article = article
    }

    func load(using service: ArticleContentService) async {
        if case .loaded = phase { return }
        phase = .loading
        do {
            let content = try await service.content(for: article)
            setContent(content)
        } catch is CancellationError {
            // View went away; nothing to show.
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// After the cached body is on screen: one user-initiated re-check of a stale cache for a
    /// recent (or saved) article, so a newsroom edit of the text shows up as ACTUALIZAT with a
    /// full diff. No timer, nothing in the background: it runs once, only while the reader is open.
    func refreshIfStale(using service: ArticleContentService, isSaved: Bool) async {
        guard case .loaded = phase else { return }
        if let updated = await service.refreshIfStale(article, isSaved: isSaved), !Task.isCancelled {
            setContent(updated)
        }
    }

    func loadRevision(using model: AppModel) async {
        revision = await model.revisionSnapshot(for: article)
    }

    private func setContent(_ content: ExtractedArticle) {
        phase = .loaded(content)
        quotes = content.method == .feedSummary ? [] : QuoteExtractor.extract(from: content.blocks)
    }

    var content: ExtractedArticle? {
        if case .loaded(let content) = phase { content } else { nil }
    }
}
