import Foundation
import StiriCore

/// „Dosare": people, institutions and places named across the local archive.
extension AppModel {
    // MARK: Index upkeep

    /// Reads names from new and edited rows after a refresh (and, the first time, from the whole
    /// archive): small batches on the store's own executor with a pause between them, newest first.
    /// Runs only while NewsRo is in front, ends when nothing is left, and never polls.
    func scheduleEntityIndexing() {
        guard isBackgroundWorkAllowed, entityIndexTask == nil, let store else { return }
        entityIndexTask = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled, await store.indexEntities() > 0 {
                // Room for the feed, the Reader and searches, which share the store.
                try? await Task.sleep(for: .milliseconds(60))
            }
            guard !Task.isCancelled else { return }
            self?.entityIndexTask = nil
        }
    }

    /// Losing focus or going idle stops it at once; what is left is read next time.
    func cancelEntityIndexing() {
        entityIndexTask?.cancel()
        entityIndexTask = nil
    }

    // MARK: Dossiers

    func showDossier(_ entity: NamedEntity) { editorialSheet = .dossier(entity) }

    /// The dossier of a topic pill or a search text, when at least two articles name it.
    func dossierEntity(matching text: String) async -> NamedEntity? {
        await store?.entity(matching: text)
    }

    func exportDossier(_ dossier: EntityDossier) {
        exportMarkdown(dossier.markdown(), fileName: "Dosar \(dossier.entity.display)")
    }

    /// People and institutions of an article that also appear elsewhere in the archive (a dossier
    /// with one article says nothing new), most prominent first.
    func dossierEntities(for article: Article, content: ExtractedArticle?) async -> [NamedEntity] {
        guard let store else { return [] }
        let title = content?.title ?? article.title, summary = article.summary
        let blocks = content?.blocks ?? []
        let found = await Task.detached(priority: .userInitiated) {
            RomanianEntityExtractor.entities(title: title, summary: summary,
                                             body: blocks.compactMap(ArticleTextFinder.text(of:)).joined(separator: "\n"))
        }.value.filter { $0.type != .location }
        let counts = await store.entityCounts(found.map(\.norm))
        return Array(found.filter { (counts[$0.norm] ?? 0) >= 2 }.prefix(8))
    }
}
