import Foundation
import StiriCore

/// Folder sync: which preferences travel, and what is reloaded after a sync brought changes.
extension AppModel {
    func connectSync() async {
        sync.settings = { [weak self] in self?.syncedSettings() ?? [:] }
        sync.onApplied = { [weak self] changes in await self?.applySyncChanges(changes) }
        await store?.setSyncObserver { [weak self] in
            Task { @MainActor [weak self] in self?.sync.mutationHappened() }
        }
        guard sync.isConnected else { return }
        // After everything visible has loaded, behind it in priority.
        Task(priority: .utility) { [weak self] in await self?.sync.syncAfterLaunch() }
    }

    /// Writes a preference; only a real change counts for sync, and never one that sync made.
    func persist(_ value: SyncSettingValue, forKey key: String) {
        guard (storedSetting(key) ?? Self.defaultSettings[key]) != value else { return }
        switch value {
        case .bool(let value): defaults.set(value, forKey: key)
        case .number(let value): defaults.set(value, forKey: key)
        case .strings(let value): defaults.set(value, forKey: key)
        }
        guard !isApplyingSync, Self.syncedSettingKeys.contains(key) else { return }
        Task { [store] in await store?.noteSettingChanged(key) }
    }

    /// Setting a preference to what it already was by default is not a choice to publish.
    private static let defaultSettings: [String: SyncSettingValue] = [
        Keys.refreshInterval: .number(Double(RefreshInterval.thirty.rawValue)), Keys.hideNoise: .bool(true), Keys.hideClickbait: .bool(false),
        Keys.disabledSources: .strings([]), Keys.readerFontScale: .number(1),
    ]

    /// Preferences that make sense on every Mac. Storage limits, the folder itself and window
    /// state belong to one Mac and stay there.
    static let syncedSettingKeys = [Keys.refreshInterval, Keys.hideNoise, Keys.hideClickbait, Keys.disabledSources, Keys.readerFontScale]

    /// Those the user has set (defaults are not published).
    private func syncedSettings() -> [String: SyncSettingValue] {
        Self.syncedSettingKeys.reduce(into: [:]) { $0[$1] = storedSetting($1) }
    }

    private func storedSetting(_ key: String) -> SyncSettingValue? {
        // `object(forKey:)` would also answer from the registered defaults.
        guard let value = defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName)?[key] else { return nil }
        switch key {
        case Keys.hideNoise, Keys.hideClickbait: return (value as? Bool).map(SyncSettingValue.bool)
        case Keys.disabledSources: return (value as? [String]).map { .strings($0.sorted()) }
        default: return (value as? Double).map(SyncSettingValue.number)
        }
    }

    private func applySyncChanges(_ changes: SyncChanges) async {
        guard let store else { return }
        // Sources first: folders, alerts and the list of hidden outlets refer to them.
        if changes.customSources { await customSources.reloadAfterSync() }
        applySyncedSettings(changes.settings)
        if changes.alerts { alertSettings = await store.alertSettings() }
        if changes.library { await reloadLibrary() }
        if changes.reads { reloadReads(await store.readIDs()) }
        if changes.smartFolders {
            await loadSmartFolders()
            if case .smartFolder(let id) = selection, smartFolder(id: id) == nil { selection = .today }
        } else if changes.reads {
            refreshSmartFolderCounts()
        }
        // First articles of sources added on another Mac.
        if changes.customSources, isBackgroundWorkAllowed { Task { [weak self] in await self?.refresh() } }
    }

    /// In one go on the main actor, so a preference the user changes at that moment is still theirs.
    private func applySyncedSettings(_ settings: [String: SyncSettingValue]) {
        isApplyingSync = true
        defer { isApplyingSync = false }
        if case .strings(let ids)? = settings[Keys.disabledSources] {
            let hidden = Set(ids)
            enabledSources = Set(allSources.filter { !hidden.contains($0.rawValue) })
            // Exactly as received, ids of sources unknown here included.
            defaults.set(ids, forKey: Keys.disabledSources)
        }
        if case .bool(let value)? = settings[Keys.hideNoise] { hideNoise = value }
        if case .bool(let value)? = settings[Keys.hideClickbait] { quickFilters.hideClickbait = value }
        if case .number(let value)? = settings[Keys.readerFontScale] { readerFontScale = min(max(value, 0.8), 1.6) }
        if case .number(let value)? = settings[Keys.refreshInterval],
           let interval = Int(exactly: value).flatMap(RefreshInterval.init(rawValue:)) { refreshInterval = interval }
    }
}
