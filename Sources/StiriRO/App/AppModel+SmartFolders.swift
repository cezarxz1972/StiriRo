import Foundation
import StiriCore
import SwiftUI

/// A folder in the editor sheet: a new one (from „+" or „Salvează ca dosar inteligent") or an
/// existing one being edited.
struct SmartFolderDraft: Identifiable {
    var folder: SmartFolder
    let isNew: Bool
    var id: String { folder.id }
}

/// „Dosare inteligente": saved local queries in the sidebar. Everything is evaluated in SQLite
/// (FTS5 + filters); counts are refreshed only after a feed refresh or a read-state change, so a
/// folder never wakes the app or touches the network.
extension AppModel {
    func loadSmartFolders() async {
        guard let store else { return }
        smartFolders = await store.smartFolders()
        refreshSmartFolderCounts()
    }

    /// One coalesced recount of every badge (a burst of read changes runs a single pass).
    func refreshSmartFolderCounts() {
        guard let store, !smartFolders.isEmpty else { return }
        smartFolderCountTask?.cancel()
        smartFolderCountTask = Task { [weak self, store] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let counts = await store.smartFolderUnreadCounts()
            guard !Task.isCancelled, let self else { return }
            if counts != self.smartFolderUnread { self.smartFolderUnread = counts }
            self.smartFolderRevision += 1
            self.smartFolderCountTask = nil
        }
    }

    func smartFolder(id: String) -> SmartFolder? {
        smartFolders.first { $0.id == id }
    }

    // MARK: Editor

    /// „+" on the sidebar section header.
    func newSmartFolder() {
        smartFolderDraft = SmartFolderDraft(folder: SmartFolder(name: "", query: ""), isNew: true)
    }

    /// „Salvează ca dosar inteligent" in the search results: the current keywords (or author
    /// filter) and outlet chip, pre-filled.
    func saveSearchAsSmartFolder() {
        let query = search.query
        let isAuthor = query.mode == .author
        let author = isAuthor ? query.trimmed : nil
        let text = isAuthor ? "" : query.trimmed
        let sources = NewsSource.allCases.filter(query.sources.contains)
        let folder = SmartFolder(name: SmartFolder.suggestedName(query: text, author: author, sources: sources),
                                 icon: isAuthor ? "person.text.rectangle" : SmartFolder.defaultIcon,
                                 query: text, authorFilter: author, sourceIDs: sources.map(\.rawValue))
        smartFolderDraft = SmartFolderDraft(folder: folder, isNew: true)
    }

    func editSmartFolder(_ folder: SmartFolder) {
        smartFolderDraft = SmartFolderDraft(folder: folder, isNew: false)
    }

    /// Saves the sheet's folder and shows it.
    func saveSmartFolder(_ draft: SmartFolderDraft) {
        var folder = draft.folder
        folder.name = folder.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if folder.name.isEmpty {
            folder.name = SmartFolder.suggestedName(query: folder.query, author: folder.author, sources: folder.sources)
        }
        folder.authorFilter = folder.author
        guard !folder.isEmpty else { return }
        smartFolderDraft = nil
        if let index = smartFolders.firstIndex(where: { $0.id == folder.id }) {
            smartFolders[index] = folder
        } else {
            folder.sortOrder = (smartFolders.map(\.sortOrder).max() ?? -1) + 1
            smartFolders.append(folder)
        }
        let saved = folder
        Task { [weak self, store] in
            await store?.upsertSmartFolder(saved)
            self?.refreshSmartFolderCounts()
        }
        if draft.isNew {
            searchText = ""
            selection = .smartFolder(saved.id)
            showPill("Dosarul „\(saved.name)” a fost salvat")
        }
    }

    func deleteSmartFolder(_ folder: SmartFolder) {
        smartFolders.removeAll { $0.id == folder.id }
        smartFolderUnread[folder.id] = nil
        if selection == .smartFolder(folder.id) { selection = .today }
        Task { [store] in await store?.deleteSmartFolder(id: folder.id) }
    }

    func moveSmartFolders(from offsets: IndexSet, to destination: Int) {
        smartFolders.move(fromOffsets: offsets, toOffset: destination)
        for index in smartFolders.indices { smartFolders[index].sortOrder = index }
        let ids = smartFolders.map(\.id)
        Task { [store] in await store?.reorderSmartFolders(ids) }
    }

    /// „Marchează toate ca citite": every unread match of the last 7 days.
    func markSmartFolderRead(_ folder: SmartFolder) {
        smartFolderUnread[folder.id] = 0
        Task { [weak self, store] in
            let ids = await store?.markSmartFolderRead(folder) ?? []
            guard let self else { return }
            self.noteMarkedRead(ids)
            self.refreshSmartFolderCounts()
        }
    }
}
