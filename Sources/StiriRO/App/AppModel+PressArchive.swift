import AppKit
import StiriCore
import UniformTypeIdentifiers

extension AppModel {
    /// A story of "Arhivă 2008–2017" opens in the Reader like any article, from the site or from the copy
    /// the Wayback Machine kept.
    func openPressArchiveStory(_ story: PressArchiveStory) {
        pressArchive.open(story) { [self] in
            let page = try await contentService.openPressArchive(story.article)
            try Task.checkCancellation()
            if let author = page.article.author { noteAuthor(author, for: page.article) }
            open(page.article)
        }
    }

    func copyPressArchive(_ stories: [PressArchiveStory]) {
        writeToPasteboard(PressArchiveExport.text(stories))
        showPill(RomanianCount.format(stories.count, one: "rezultat copiat", many: "rezultate copiate"))
    }

    func exportPressArchiveJSON(_ stories: [PressArchiveStory], query: PressArchiveQuery) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = PressArchiveExport.name(query) + ".json"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.title = "Exportă: Arhivă \(query.yearsLabel)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try PressArchiveExport.json(stories, query: query).write(to: url, options: .atomic)
            showPill(RomanianCount.format(stories.count, one: "rezultat exportat", many: "rezultate exportate"))
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
