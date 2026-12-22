import Foundation
import StiriCore

/// „Cine a dat primul & ce unghi are": what the comparison panel needs beyond the headlines.
extension AppModel {
    /// Publication times known to the minute, including those read from the pages since.
    func exactDates(for articles: [Article]) -> [String: Date] {
        articles.reduce(into: [:]) { dates, article in
            if let known = publishedDate(for: article), known.precision > .day { dates[article.id] = known.date }
        }
    }

    /// Bylines learned since the feed was read (enrichment, Reader).
    func knownAuthors(for articles: [Article]) -> [String: String] {
        articles.reduce(into: [:]) { $0[$1.id] = author(for: $1) }
    }

    func copyComparison(_ comparison: StoryComparison) {
        writeToPasteboard(comparison.toMarkdown())
        showPill("Comparația a fost copiată")
    }

    /// Reads the sibling texts (cache first, then one page each, two at a time) and reports their
    /// density. Cancelled with the panel; a page that fails simply has no numbers.
    func loadDensities(for articles: [Article], onDensity: (String, FactualDensity) -> Void) async {
        guard !isAppIdle else { return }
        await withTaskGroup(of: (String, FactualDensity)?.self) { [contentService] group in
            var remaining = articles.prefix(8).makeIterator()
            func addNext() {
                guard let article = remaining.next() else { return }
                group.addTask {
                    guard let content = try? await contentService.content(for: article), content.method != .feedSummary else { return nil }
                    return (article.id, EditorialQualityAnalyzer.density(of: content))
                }
            }
            addNext()
            addNext()
            while let result = await group.next() {
                if Task.isCancelled { group.cancelAll(); return }
                if let result { onDensity(result.0, result.1) }
                addNext()
            }
        }
    }
}
