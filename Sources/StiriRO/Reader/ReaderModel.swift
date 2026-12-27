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
    /// On-demand Wayback Machine state (link rot: 404/410, unreachable, empty body).
    private(set) var wayback: WaybackPhase = .idle
    /// Set while the body on screen is the archived copy (amber banner).
    private(set) var archivedSnapshot: WaybackSnapshot?
    /// Last vertical scroll offset, so a reader tab comes back exactly where it was left.
    /// Not observed: written on every scroll frame without re-rendering anything.
    @ObservationIgnored var scrollOffset: Double = 0

    init(article: Article) {
        self.article = article
    }

    enum WaybackPhase: Equatable {
        case idle
        case checking
        case found(WaybackSnapshot)
        case loadingCopy(WaybackSnapshot)
        case notArchived
        case failed(String)
    }

    /// The live page could not be read: show the „Caută în Wayback Machine" card.
    var offersWayback: Bool {
        switch phase {
        case .failed: true
        case .loaded(let content): archivedSnapshot == nil && (content.method == .feedSummary || content.blocks.isEmpty)
        case .loading: false
        }
    }

    /// „Caută în Wayback Machine" / „Verifică arhiva Wayback": one lookup, only on a click.
    func checkWayback(using service: WaybackService) async {
        if case .checking = wayback { return }
        wayback = .checking
        do {
            let snapshot = try await service.closestSnapshot(for: article.url)
            guard !Task.isCancelled else { return }
            wayback = snapshot.map(WaybackPhase.found) ?? .notArchived
        } catch is CancellationError {
            wayback = .idle
        } catch {
            wayback = .failed(error.localizedDescription)
        }
    }

    /// „Citește copia în Reader": the raw capture's clean text replaces the body on screen.
    func loadArchivedCopy(_ snapshot: WaybackSnapshot, using service: WaybackService) async {
        wayback = .loadingCopy(snapshot)
        do {
            let content = try await service.archivedContent(of: snapshot, article: article)
            guard !Task.isCancelled else { return }
            archivedSnapshot = snapshot
            setContent(content)
            wayback = .idle
        } catch is CancellationError {
            wayback = .found(snapshot)
        } catch {
            wayback = .failed(error.localizedDescription)
        }
    }

    func dismissWayback() {
        wayback = .idle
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
        guard case .loaded = phase, archivedSnapshot == nil else { return }
        if let updated = await service.refreshIfStale(article, isSaved: isSaved), !Task.isCancelled {
            setContent(updated)
        }
    }

    func loadRevision(using model: AppModel) async {
        revision = await model.revisionSnapshot(for: article)
    }

    private func setContent(_ content: ExtractedArticle) {
        // A story found only in the archive says so above its text.
        if archivedSnapshot == nil { archivedSnapshot = content.archivedCopyURL.flatMap(WaybackSnapshot.init(copyURL:)) }
        phase = .loaded(content)
        quotes = content.method == .feedSummary ? [] : QuoteExtractor.extract(from: content.blocks)
    }

    var content: ExtractedArticle? {
        if case .loaded(let content) = phase { content } else { nil }
    }
}
