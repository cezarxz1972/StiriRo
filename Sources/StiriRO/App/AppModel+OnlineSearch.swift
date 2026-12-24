import AppKit
import StiriCore

extension AppModel {
    /// ⇧⌘F: the "Căutare online" page. Nothing is searched until something is typed there.
    func showOnlineSearch() {
        if search.isActive { searchText = "" }
        isWorkspaceVisible = false
        if !path.isEmpty { path.removeAll() }
        selection = .onlineSearch
    }

    /// A Google News result opens in the Reader, like any article. Its link reaches the outlet's page
    /// only inside a browser, so the first time a small sheet follows it.
    func openOnlineResult(_ result: NewsSearchResult) { editorialSheet = .onlineResult(result) }

    func openInDefaultBrowser(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return }
        NSWorkspace.shared.open(url)
    }
}
