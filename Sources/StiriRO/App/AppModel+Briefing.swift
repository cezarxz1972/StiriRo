import Foundation
import StiriCore

/// „Briefing": what the page takes from the rest of the app, and its Markdown export.
extension AppModel {
    /// Outlets offered as chips: the built-in and custom sources that are not hidden by „Filtru".
    var briefingSources: [NewsSource] { allSources.filter(enabledSources.contains) }

    var briefingFeed: BriefingModel.Feed {
        BriefingModel.Feed(stories: stories, articles: cachedArticles + wire.map(\.article), homepageSlugs: homepageSlugs,
                           sources: briefingSources, hideClickbait: quickFilters.hideClickbait)
    }

    /// Archive requests run only while Briefing is the page on screen and NewsRo is in front.
    func updateBriefingActivity() {
        let isShown = selection == .briefing && searchText.isEmpty && !isAppIdle
        briefing.setActivity(isShown: isShown, allowsNetwork: isShown && isBackgroundWorkAllowed)
    }

    func copyBriefing() {
        writeToPasteboard(briefingMarkdown())
        showPill("Briefingul a fost copiat")
    }

    func exportBriefing() {
        exportMarkdown(briefingMarkdown(), fileName: briefing.briefing.exportName)
    }

    private func briefingMarkdown() -> String {
        briefing.briefing.markdown { [weak self] article in self?.author(for: article) }
    }
}
