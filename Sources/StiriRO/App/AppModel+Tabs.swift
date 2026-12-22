import AppKit
import StiriCore
import SwiftUI

/// Which part of the tab workspace a reader fills.
enum ReaderPane: Hashable {
    /// The classic pushed reader (feed → article), or a tab without a split.
    case single
    /// Left pane of „Compară alături" (owns the toolbar).
    case primary
    /// Right pane of „Compară alături" (compact header: outlet picker, swap, close).
    case secondary
}

extension AppModel {
    // MARK: Tabs

    /// ⌘Click / „Deschide în tab nou". The reader already on screen (if any) becomes the first
    /// tab, so nothing the user was reading is lost; an article already open is focused.
    func openInNewTab(_ article: Article) {
        adoptPushedReader()
        if case .opened(_, let evicted?) = tabs.open(article) {
            showPill("Maximum \(tabs.capacity) taburi: s-a închis „\(evicted.title.prefix(40))”")
        }
        isWorkspaceVisible = true
        pruneReaderModels()
        noteOpened(article)
        // Remote archive hits opened from search are kept locally, as for a pushed reader.
        if search.isActive { Task { [store] in await store?.storeArchive([article]) } }
    }

    /// Moves the pushed reader (feed → article) into the tab workspace.
    private func adoptPushedReader() {
        guard !isWorkspaceVisible, let current = path.last else { return }
        tabs.open(current)
        path.removeAll()
    }

    func activateTab(_ id: Int) {
        tabs.activate(id)
        isWorkspaceVisible = true
    }

    /// ⌘1…⌘8 (zero-based position).
    func activateTab(at position: Int) {
        guard isWorkspaceVisible else { return }
        tabs.activate(index: position)
    }

    func selectNextTab() { if isWorkspaceVisible { tabs.selectNext() } }
    func selectPreviousTab() { if isWorkspaceVisible { tabs.selectPrevious() } }

    func closeTab(_ id: Int) {
        tabs.close(id)
        if tabs.isEmpty { isWorkspaceVisible = false }
        pruneReaderModels()
    }

    func closeOtherTabs(keeping id: Int) {
        tabs.closeOthers(keeping: id)
        pruneReaderModels()
    }

    /// Back to the list under the workspace; the tabs stay for the „Taburi" button.
    func showFeed() { isWorkspaceVisible = false }

    func showTabs() {
        guard !tabs.isEmpty else { return }
        isWorkspaceVisible = true
    }

    /// ⌘W. In the main window: the active tab (several tabs), the only tab (back to the list),
    /// or the pushed reader. Only with nothing open, or in another window (Settings), does it
    /// close the window, as everywhere on macOS.
    func performCloseCommand() {
        let key = NSApp.keyWindow
        if let key, key.attachedSheet == nil, isMainWindow(key) {
            if isWorkspaceVisible, let active = tabs.activeID {
                closeTab(active)
                return
            }
            if !path.isEmpty {
                path.removeLast()
                return
            }
        }
        key?.performClose(nil)
    }

    /// ⌘T: a new tab for any link (the „Deschide link în Reader" prompt).
    func newTab() { editorialSheet = .openLink(newTab: true) }

    /// ⇧⌘O.
    func showOpenLink() { editorialSheet = .openLink(newTab: false) }

    // MARK: Split reader („Compară alături")

    /// Opens `other` side by side with `article`, entering the tab workspace when needed.
    func compareSideBySide(_ article: Article, with other: Article) {
        guard article.id != other.id else { return }
        if isWorkspaceVisible, tabs.active?.item.id == article.id {
            // Already in front.
        } else {
            adoptPushedReader()
            tabs.open(article)
            isWorkspaceVisible = true
        }
        tabs.attachSplit(other)
        pruneReaderModels()
        noteOpened(other)
    }

    /// The split-view toolbar toggle: closes the split, or opens it with the first sibling
    /// outlet covering the story (else another open tab).
    func toggleSplit(for article: Article) {
        if isWorkspaceVisible, let active = tabs.active, active.item.id == article.id, active.isSplit {
            closeSplit()
            return
        }
        guard let other = splitCandidates(for: article).first else {
            showPill("Nicio altă sursă de comparat pentru acest subiect")
            return
        }
        compareSideBySide(article, with: other)
    }

    /// The right pane shows another article (outlet picker, coverage link inside the pane).
    func setSplitArticle(_ other: Article) {
        guard tabs.attachSplit(other) else { return }
        pruneReaderModels()
        noteOpened(other)
    }

    func swapSplit() { tabs.swapSplit() }

    func closeSplit() {
        tabs.detachSplit()
        pruneReaderModels()
    }

    /// What the right pane can show: the other outlets covering the story, then the other open
    /// tabs (any article).
    func splitCandidates(for article: Article) -> [Article] {
        var seen: Set<String> = [article.id]
        var found: [Article] = []
        for other in story(containing: article)?.allArticles ?? [] where seen.insert(other.id).inserted {
            found.append(other)
        }
        for tab in tabs.tabs where seen.insert(tab.item.id).inserted {
            found.append(tab.item)
        }
        return found
    }

    /// Esc in a reader: closes the split pane, then (one tab) the workspace, or pops the
    /// pushed reader. With several tabs open it does nothing (⌘W closes a tab) and returns false,
    /// so the key still leaves full screen.
    func readerEscape(pane: ReaderPane) -> Bool {
        if isWorkspaceVisible {
            if pane == .secondary || tabs.active?.isSplit == true {
                closeSplit()
            } else if tabs.count == 1, let active = tabs.activeID {
                closeTab(active)
            } else {
                return false
            }
        } else if !path.isEmpty {
            path.removeLast()
        } else {
            return false
        }
        return true
    }

    // MARK: Reader state per tab

    /// The tab's reader state, kept while the article is open in any tab or split pane, so
    /// switching back shows the text and scroll position at once with zero reload.
    func readerModel(for article: Article) -> ReaderModel {
        if let existing = readerModels[article.id] { return existing }
        let created = ReaderModel(article: article)
        readerModels[article.id] = created
        return created
    }

    func pruneReaderModels() {
        let keep = tabs.retainedItemIDs
        readerModels = readerModels.filter { keep.contains($0.key) }
    }

    // MARK: Windows

    func registerMainWindow(_ window: NSWindow) { mainWindows.add(window) }

    func isMainWindow(_ window: NSWindow) -> Bool { mainWindows.contains(window) }

    // MARK: Any link in the Reader (⇧⌘O)

    /// Fetches and extracts `url` (10 s), optionally saves it offline in Salvate (+ FTS5), then
    /// opens it in the Reader: in a new tab for ⌘T, else like any article.
    func openExternalLink(_ url: URL, inNewTab: Bool, saveOffline: Bool) async throws {
        let page = try await contentService.openExternal(url)
        try Task.checkCancellation()
        // Facts the page names reach every card and the index, like any article read.
        if let author = page.content.author { noteAuthor(author, for: page.article) }
        if saveOffline {
            savedIDs.insert(page.article.id)
            await store?.saveExternal(page.article, content: page.content)
            await reloadLibrary()
        }
        if search.isActive { searchText = "" }
        if inNewTab || isWorkspaceVisible {
            openInNewTab(page.article)
        } else {
            open(page.article)
        }
    }

    // MARK: Quick Look

    /// Body for the Quick Look panel: the cached extraction, else a fetch the panel cancels when
    /// it closes.
    func quickLookContent(for article: Article) async -> ExtractedArticle? {
        try? await contentService.content(for: article)
    }
}
