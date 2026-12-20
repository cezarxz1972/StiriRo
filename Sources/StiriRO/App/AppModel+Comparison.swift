import StiriCore
import SwiftUI

/// "Cine a dat primul": the outlet comparison of the story open in the reader.
extension AppModel {
    /// The comparison with every byline, page date and lead learned so far.
    func comparison(for story: RankedStory) -> StoryComparison? {
        guard story.sourceCount > 1 else { return nil }
        return StoryComparisonBuilder.build(
            story.allArticles,
            author: { self.author(for: $0) },
            date: { self.publishedDate(for: $0) },
            lead: { self.comparisonLeads[$0.id] }
        )
    }

    func isComparisonExpanded(for article: Article) -> Bool { expandedComparisons.contains(article.id) }

    func setComparisonExpanded(_ expanded: Bool, for article: Article) {
        if expanded { expandedComparisons.insert(article.id) } else { expandedComparisons.remove(article.id) }
    }

    /// `N surse` badge: opens the story (if it is not already open) with the panel expanded.
    func openComparison(_ article: Article) {
        setComparisonExpanded(true, for: article)
        open(article)
        comparisonScrollRequest += 1
    }

    /// Another outlet's version of the open story: replaces the article instead of stacking it,
    /// so Esc / Back still returns to the feed.
    func switchReader(to article: Article) {
        guard !path.isEmpty, path.last?.id != article.id else { return }
        setComparisonExpanded(true, for: article)
        path[path.count - 1] = article
        recordOpened(article)
    }

    /// Bylines go through the shared enrichment queue (read once ever, persisted); a missing lead
    /// is read from the page's own description.
    func hydrateComparison(_ articles: [Article]) async {
        articles.forEach(cardAppeared)
        let leadless = articles.filter { $0.summary.isEmpty && comparisonLeads[$0.id] == nil }
        guard !leadless.isEmpty else { return }
        await comparisonHydrator.hydrate(leadless, authors: false, summaries: true) { [weak self] article in
            await self?.noteComparisonLead(article)
        }
    }

    private func noteComparisonLead(_ article: Article) {
        if !article.summary.isEmpty { comparisonLeads[article.id] = article.summary }
    }

    func copyComparison(_ comparison: StoryComparison) {
        writeToPasteboard(comparison.toMarkdown())
        showPill("Comparația a fost copiată")
    }
}
