import Foundation
import StiriCore

/// „Briefing": what the page takes from the rest of the app, and its exports.
extension AppModel {
    /// Outlets offered as chips: the built-in and custom sources that are not hidden by „Filtru".
    var briefingSources: [NewsSource] { allSources.filter(enabledSources.contains) }

    var briefingFeed: BriefingModel.Feed {
        BriefingModel.Feed(stories: stories, articles: cachedArticles + wire.map(\.article), homepageSlugs: homepageSlugs,
                           sources: briefingSources, hideClickbait: quickFilters.hideClickbait)
    }

    /// A day being read goes on while Briefing is the page, also behind another app or in the Dock.
    func updateBriefingActivity() {
        let isOpen = selection == .briefing && searchText.isEmpty
        briefing.setActivity(isShown: isOpen && !isAppIdle, allowsNetwork: isOpen && !visibility.isSystemAsleep,
                             isInFront: isOpen && isBackgroundWorkAllowed)
    }

    /// A line of the page came on screen with a headline made from its address.
    func lineAppeared(_ article: Article) {
        guard article.needsTitleHydration, !briefing.lineAppeared(article) else { return }
        cardAppeared(article)
    }

    func copyBriefing() {
        writeToPasteboard(briefingMarkdown())
        showPill("Briefingul a fost copiat")
    }

    /// Markdown keeps the domains and the summaries of the page; a table or a printed page lists its stories.
    func exportBriefing(_ format: PressReviewExporter.Format) {
        let shown = briefing.briefing
        guard format != .markdown else { return exportMarkdown(briefingMarkdown(), fileName: shown.exportName) }
        exportPressReview(format, articles: shown.sections.flatMap(\.items).map(\.article),
                          title: "Briefing \(shown.day.title) (\(shown.period.label))", name: shown.exportName)
    }

    private func briefingMarkdown() -> String {
        briefing.briefing.markdown { [weak self] article in self?.author(for: article) }
    }
}
