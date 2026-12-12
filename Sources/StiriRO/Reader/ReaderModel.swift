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

    init(article: Article) {
        self.article = article
    }

    func load(using service: ArticleContentService) async {
        if case .loaded = phase { return }
        phase = .loading
        do {
            let content = try await service.content(for: article)
            phase = .loaded(content)
        } catch is CancellationError {
            // View went away; nothing to show.
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    var content: ExtractedArticle? {
        if case .loaded(let content) = phase { content } else { nil }
    }
}
