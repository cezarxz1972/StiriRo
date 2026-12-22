import AppKit
import Foundation
import Observation
import StiriCore

/// Settings › Sincronizare & Backup: the chosen folder, the automatic-sync switch and the state of
/// the last sync. Nothing polls or watches the folder: a sync runs after launch, a few seconds
/// after the user changed something, or on „Sincronizează acum".
@Observable
@MainActor
final class SyncModel {
    /// The connected folder, for display. nil when none is connected.
    private(set) var folderPath: String?
    private(set) var isSyncing = false
    private(set) var lastSyncAt: Date?
    /// „Primite 3 · trimise 12".
    private(set) var lastSummary: String?
    private(set) var errorMessage: String?
    var isAutomatic: Bool {
        didSet {
            guard isAutomatic != oldValue else { return }
            defaults.set(isAutomatic, forKey: Keys.automatic)
            if isAutomatic { mutationHappened() } else { cancelPending() }
        }
    }

    var isConnected: Bool { folderPath != nil }

    /// This Mac's preferences, read just before a sync.
    @ObservationIgnored var settings: @MainActor () -> [String: SyncSettingValue] = { [:] }
    /// Reloads what a sync changed.
    @ObservationIgnored var onApplied: @MainActor (SyncChanges) async -> Void = { _ in }

    /// Quiet time after the last change before it is written.
    private static let debounce: Duration = .seconds(4)

    private enum Keys {
        static let bookmark = "syncFolderBookmark"
        static let isScoped = "syncFolderBookmarkIsScoped"
        static let automatic = "syncAutomatically"
        static let lastSync = "syncLastDate"
        static let lastSummary = "syncLastSummary"
    }

    private let service: FolderSyncService?
    private let defaults = UserDefaults.standard
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var runsAgain = false

    init(store: ArticleStore?) {
        service = store.map { FolderSyncService(store: $0) }
        isAutomatic = defaults.object(forKey: Keys.automatic) as? Bool ?? true
        lastSyncAt = defaults.object(forKey: Keys.lastSync) as? Date
        lastSummary = defaults.string(forKey: Keys.lastSummary)
        // Resolved without touching the disk of a sleeping or remote volume beyond the bookmark.
        folderPath = resolveFolder().map(Self.displayPath)
        if folderPath == nil, defaults.data(forKey: Keys.bookmark) != nil {
            errorMessage = SyncError.folderMissing.errorDescription
        }
    }

    // MARK: Folder

    /// „Alege folderul de sincronizare…"
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Sincronizează aici"
        panel.message = "Alege un folder din iCloud Drive, Dropbox sau de pe un disc partajat. \(Brand.name) păstrează acolo un singur fișier, \(FolderSyncService.fileName)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer { if isAccessing { url.stopAccessingSecurityScopedResource() } }
        guard storeBookmark(for: url) else {
            errorMessage = "Folderul nu a putut fi reținut. Alege alt folder."
            return
        }
        folderPath = Self.displayPath(url)
        errorMessage = nil
        syncNow()
    }

    /// „Deconectează folderul": the file stays where it is, for the other Macs.
    func disconnect() {
        cancelPending()
        for key in [Keys.bookmark, Keys.isScoped, Keys.lastSync, Keys.lastSummary] { defaults.removeObject(forKey: key) }
        folderPath = nil
        lastSyncAt = nil
        lastSummary = nil
        errorMessage = nil
    }

    func revealInFinder() {
        guard let folder = resolveFolder() else { return }
        NSWorkspace.shared.activateFileViewerSelecting([folder.appending(path: FolderSyncService.fileName)])
    }

    /// Security-scoped when the system grants it; a plain bookmark otherwise (NewsRo is not
    /// sandboxed, so both give access). Either follows the folder when it is moved or renamed.
    private func storeBookmark(for url: URL) -> Bool {
        if let scoped = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(scoped, forKey: Keys.bookmark)
            defaults.set(true, forKey: Keys.isScoped)
            return true
        }
        guard let plain = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else { return false }
        defaults.set(plain, forKey: Keys.bookmark)
        defaults.set(false, forKey: Keys.isScoped)
        return true
    }

    private func resolveFolder() -> URL? {
        guard let data = defaults.data(forKey: Keys.bookmark) else { return nil }
        var isStale = false
        var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
        if defaults.bool(forKey: Keys.isScoped) { options.insert(.withSecurityScope) }
        guard let url = try? URL(resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &isStale) else { return nil }
        if isStale {
            let isAccessing = url.startAccessingSecurityScopedResource()
            _ = storeBookmark(for: url)
            if isAccessing { url.stopAccessingSecurityScopedResource() }
        }
        return url
    }

    private static func displayPath(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        return (trimmed.replacing("/Library/Mobile Documents/com~apple~CloudDocs", with: "/iCloud Drive") as NSString).abbreviatingWithTildeInPath
    }

    // MARK: Running

    /// The user changed something that syncs: one write a few seconds after the last change.
    func mutationHappened() {
        guard isConnected, isAutomatic else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: Self.debounce)
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            await self.run()
        }
    }

    /// Leaving the app or quitting: what is waiting is written now, so no timer stays behind.
    func flushPending() async {
        guard pending != nil else { return }
        cancelPending()
        await run()
    }

    func syncAfterLaunch() async {
        guard isConnected, isAutomatic else { return }
        await run()
    }

    func syncNow() {
        cancelPending()
        Task { [weak self] in await self?.run() }
    }

    private func cancelPending() {
        pending?.cancel()
        pending = nil
    }

    /// One sync at a time; a change made during one is written right after it.
    private func run() async {
        guard let service, isConnected else { return }
        guard !isSyncing else {
            runsAgain = true
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        repeat {
            runsAgain = false
            guard let folder = resolveFolder() else {
                errorMessage = SyncError.folderMissing.errorDescription
                return
            }
            let isAccessing = folder.startAccessingSecurityScopedResource()
            defer { if isAccessing { folder.stopAccessingSecurityScopedResource() } }
            do {
                let report = try await service.synchronize(folder: folder, settings: settings())
                // Disconnected meanwhile: nothing more to show.
                guard isConnected else { return }
                if !report.changes.isEmpty { await onApplied(report.changes) }
                let now = Date.now
                lastSyncAt = now
                lastSummary = report.summary
                errorMessage = nil
                defaults.set(now, forKey: Keys.lastSync)
                defaults.set(report.summary, forKey: Keys.lastSummary)
            } catch {
                errorMessage = (error as? SyncError)?.errorDescription ?? error.localizedDescription
                return
            }
        } while runsAgain
    }
}
