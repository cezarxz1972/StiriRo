import Foundation

/// Sync bookkeeping (schema v9, `sync_state`): when a definition or preference last changed and
/// what the user deleted. Written only by the methods a user action goes through, never by
/// triggers: rows removed by automatic cleaning are not deletions and must not travel.
extension ArticleStore {
    enum SyncKind: String {
        case saved, history, read, source, folder, alerts, setting
    }

    static func createSyncStateTable(_ db: SQLiteDatabase) throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS sync_state (
                kind TEXT NOT NULL,
                key TEXT NOT NULL,
                updated_at REAL NOT NULL,
                deleted_at REAL,
                PRIMARY KEY (kind, key)) WITHOUT ROWID
            """)
    }

    /// Called after each user change worth syncing (not for changes a sync brought in).
    public func setSyncObserver(_ observer: (@Sendable () -> Void)?) { syncObserver = observer }

    // MARK: Changes by the user

    /// The entity exists (again), as of `date`.
    func noteChange(_ kind: SyncKind, _ key: String, at date: Date = .now, notify: Bool = true) {
        switch kind {
        case .saved, .history, .read:
            // Their rows carry the date themselves.
            try? db.execute("DELETE FROM sync_state WHERE kind = ? AND key = ?", [.text(kind.rawValue), .text(key)])
        case .source, .folder, .alerts, .setting:
            setSyncState(kind, key, updated: later(than: syncDate(kind, key), date), deleted: nil)
        }
        if notify { syncObserver?() }
    }

    /// The user removed the entity. The deletion is never older than what it deletes, even when
    /// that came from a Mac whose clock runs ahead.
    func noteDeletion(_ kind: SyncKind, _ key: String, of existing: Date? = nil, at date: Date = .now, notify: Bool = true) {
        let moment = later(than: existing ?? syncDate(kind, key), date)
        setSyncState(kind, key, updated: moment, deleted: moment)
        if notify { syncObserver?() }
    }

    public func noteSettingChanged(_ key: String, at date: Date = .now) { noteChange(.setting, key, at: date) }

    private func later(than previous: Date?, _ date: Date) -> Date {
        previous.map { max(date, $0.addingTimeInterval(0.001)) } ?? date
    }

    func syncDate(_ kind: SyncKind, _ key: String) -> Date? {
        (try? db.query("SELECT updated_at FROM sync_state WHERE kind = ? AND key = ?", [.text(kind.rawValue), .text(key)]) {
            Date(timeIntervalSince1970: $0.double(0))
        })?.first
    }

    private func setSyncState(_ kind: SyncKind, _ key: String, updated: Date, deleted: Date?) {
        try? db.execute("INSERT OR REPLACE INTO sync_state (kind, key, updated_at, deleted_at) VALUES (?, ?, ?, ?)",
                        [.text(kind.rawValue), .text(key), .double(updated.timeIntervalSince1970),
                         deleted.map { .double($0.timeIntervalSince1970) } ?? .null])
    }

    /// Tombstones older than 90 days have reached every Mac that still syncs.
    func pruneSyncState(now: Date) {
        try? db.execute("DELETE FROM sync_state WHERE deleted_at IS NOT NULL AND deleted_at < ?",
                        [.double(now.addingTimeInterval(-SyncPayload.tombstoneLifetime).timeIntervalSince1970)])
    }

    // MARK: Merge

    /// Merges `remote` with this store and applies the result here, in one uninterrupted step (so
    /// nothing the user does meanwhile is lost). Returns what the file should now contain.
    public func synchronize(with remote: SyncPayload?, settings: [String: SyncSettingValue], now: Date = .now)
        -> (payload: SyncPayload, changes: SyncChanges, imported: Int) {
        pruneSyncState(now: now)
        var alertsJoined = false
        // Definitions from before sync existed have no date of their own. The first Mac to connect
        // publishes its preferences; the others adopt them.
        for key in settings.keys where syncDate(.setting, key) == nil && !(remote?.settings.contains { $0.id == key } ?? false) {
            setSyncState(.setting, key, updated: now, deleted: nil)
        }
        let ownAlerts = alertSettings()
        if syncDate(.alerts, SyncPayload.alertsID) == nil, ownAlerts != AlertSettings() {
            // Rules made on both Macs before they met: the watch-lists are joined, none is lost.
            if let theirs = remote?.alerts.first?.value {
                var joined = theirs
                joined.keywords = AlertSettings.parseKeywords((theirs.keywords + ownAlerts.keywords).joined(separator: "\n"))
                joined.watchedSources.formUnion(ownAlerts.watchedSources)
                putAlertSettings(joined)
                alertsJoined = joined != ownAlerts
            }
            setSyncState(.alerts, SyncPayload.alertsID, updated: later(than: remote?.alerts.first?.updatedAt, now), deleted: nil)
        }
        let local = syncPayload(settings: settings)
        let merged = SyncPayload.merge(local, remote ?? SyncPayload(), now: now)
        var changes = SyncChanges(), imported = 0
        if merged != local { try? db.transaction { (changes, imported) = self.apply(merged, over: local, now: now) } }
        if alertsJoined { changes.alerts = true }
        return (merged, changes, imported)
    }

    /// This Mac's side.
    func syncPayload(settings: [String: SyncSettingValue]) -> SyncPayload {
        var payload = SyncPayload()
        let state = syncState()
        func tombstones<Value>(_ kind: SyncKind, except live: Set<String>) -> [SyncRecord<Value>] {
            (state[kind] ?? [:]).compactMap { key, entry in
                guard let deleted = entry.deleted, !live.contains(key) else { return nil }
                return SyncRecord(id: key, deletedAt: deleted)
            }
        }
        func updated(_ kind: SyncKind, _ key: String, default date: Date) -> Date { state[kind]?[key]?.updated ?? date }

        let saved = (try? db.query("""
            SELECT s.json, s.date, e.json, e.date FROM saved s LEFT JOIN extracted e ON e.id = s.id
            """) { row -> SyncRecord<SyncedArticle>? in
            guard let article = row.blob(0).flatMap({ try? self.decoder.decode(Article.self, from: $0) }) else { return nil }
            let content = row.blob(2).flatMap { try? self.decoder.decode(ExtractedArticle.self, from: $0) }
            return SyncRecord(id: article.id, updatedAt: Date(timeIntervalSince1970: row.double(1)),
                              value: SyncedArticle(article: article, content: content?.method == .feedSummary ? nil : content,
                                                   contentDate: content == nil ? nil : Date(timeIntervalSince1970: row.double(3))))
        }) ?? []
        payload.savedArticles = saved + tombstones(.saved, except: Set(saved.map(\.id)))

        let history = (try? db.query("SELECT json, date FROM history ORDER BY date DESC LIMIT \(SyncPayload.historyLimit)") { row -> SyncRecord<SyncedVisit>? in
            guard let article = row.blob(0).flatMap({ try? self.decoder.decode(Article.self, from: $0) }) else { return nil }
            return SyncRecord(id: article.id, updatedAt: Date(timeIntervalSince1970: row.double(1)), value: SyncedVisit(article: article))
        }) ?? []
        payload.readHistory = history + tombstones(.history, except: Set(history.map(\.id)))

        let reads = (try? db.query("SELECT id, read FROM reads ORDER BY read DESC LIMIT \(SyncPayload.historyLimit)") { row in
            row.text(0).map { SyncRecord(id: $0, updatedAt: Date(timeIntervalSince1970: row.double(1)), value: SyncedReadMark()) }
        }) ?? []
        payload.readMarks = reads + tombstones(.read, except: Set(reads.map(\.id)))

        let sources = customSources()
        payload.customSources = sources.map { source in
            var shared = source
            // The logo file stays on this Mac; the other one downloads its own from `logoURL`.
            shared.logoFilename = nil
            shared.addedAt = SyncClock.rounded(source.addedAt)
            return SyncRecord(id: source.id, updatedAt: updated(.source, source.id, default: source.addedAt), value: shared)
        } + tombstones(.source, except: Set(sources.map(\.id)))

        let folders = smartFolders()
        payload.smartFolders = folders.map { folder in
            var shared = folder
            shared.createdAt = SyncClock.rounded(folder.createdAt)
            return SyncRecord(id: folder.id, updatedAt: updated(.folder, folder.id, default: folder.createdAt), value: shared)
        } + tombstones(.folder, except: Set(folders.map(\.id)))

        if let date = state[.alerts]?[SyncPayload.alertsID]?.updated {
            payload.alerts = [SyncRecord(id: SyncPayload.alertsID, updatedAt: date, value: alertSettings())]
        }
        payload.settings = settings.compactMap { key, value in
            state[.setting]?[key].map { SyncRecord(id: key, updatedAt: $0.updated, value: value) }
        }
        // Same order and bounds as a merged payload, so "nothing new" compares equal.
        return payload
    }

    private func syncState() -> [SyncKind: [String: (updated: Date, deleted: Date?)]] {
        var state: [SyncKind: [String: (updated: Date, deleted: Date?)]] = [:]
        _ = try? db.query("SELECT kind, key, updated_at, deleted_at FROM sync_state") { row -> Bool? in
            guard let kind = row.text(0).flatMap(SyncKind.init(rawValue:)), let key = row.text(1) else { return nil }
            state[kind, default: [:]][key] = (Date(timeIntervalSince1970: row.double(2)),
                                              row.isNull(3) ? nil : Date(timeIntervalSince1970: row.double(3)))
            return nil
        }
        return state
    }

    // MARK: Apply

    /// Writes the records that differ, with their own dates: a change received is not a change made.
    private func apply(_ merged: SyncPayload, over local: SyncPayload, now: Date) -> (SyncChanges, Int) {
        var changes = SyncChanges()
        var imported = 0

        /// Records that differ from the local copy; a tombstone counts only when it removes something.
        func each<Value>(_ kind: SyncKind, _ merged: [SyncRecord<Value>], _ local: [SyncRecord<Value>],
                         write: (SyncRecord<Value>, Value) -> Bool, delete: (String) -> Void) -> Bool {
            let known = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var changed = false
            for record in merged where known[record.id] != record {
                if let value = record.value, !record.isDeleted {
                    guard write(record, value) else { continue }
                    switch kind {
                    case .saved, .history, .read:
                        try? db.execute("DELETE FROM sync_state WHERE kind = ? AND key = ?", [.text(kind.rawValue), .text(record.id)])
                    default:
                        setSyncState(kind, record.id, updated: record.updatedAt, deleted: nil)
                    }
                } else {
                    setSyncState(kind, record.id, updated: record.updatedAt, deleted: record.updatedAt)
                    guard let existing = known[record.id], !existing.isDeleted else { continue }
                    delete(record.id)
                }
                changed = true
                imported += 1
            }
            return changed
        }

        changes.library = each(.saved, merged.savedArticles, local.savedArticles, write: { record, saved in
            guard saved.article.id == record.id, Self.isWebURL(saved.article.url) else { return false }
            storeSynced(saved.article, table: "saved", at: record.updatedAt)
            if let content = saved.content {
                let date = SyncClock.date(saved.contentUpdatedAt ?? 0)
                let own = extractedDate(id: record.id).map(SyncClock.rounded)
                if own == nil || own != date || extracted(id: record.id) != content {
                    storeExtracted(content, id: record.id, at: date)
                    indexBody(content, for: saved.article, now: now)
                }
            }
            return true
        }, delete: { id in try? db.execute("DELETE FROM saved WHERE id = ?", [.text(id)]) })

        // Local history follows its own 7-day window; older visits stay in the file only.
        let window = now.addingTimeInterval(-Self.retention)
        let visited = each(.history, merged.readHistory, local.readHistory, write: { record, visit in
            guard record.updatedAt >= window, visit.article.id == record.id, Self.isWebURL(visit.article.url) else { return false }
            storeSynced(visit.article, table: "history", at: record.updatedAt)
            return true
        }, delete: { id in try? db.execute("DELETE FROM history WHERE id = ?", [.text(id)]) })
        changes.library = changes.library || visited

        let oldestKept = db.integer("SELECT count(*) FROM reads") >= Self.readLimit
            ? (try? db.query("SELECT min(read) FROM reads") { $0.double(0) })?.first ?? 0 : 0
        changes.reads = each(.read, merged.readMarks, local.readMarks, write: { record, _ in
            guard record.updatedAt.timeIntervalSince1970 > oldestKept else { return false }
            try? db.execute("INSERT OR REPLACE INTO reads (id, read) VALUES (?, ?)", [.text(record.id), .double(record.updatedAt.timeIntervalSince1970)])
            return true
        }, delete: { id in try? db.execute("DELETE FROM reads WHERE id = ?", [.text(id)]) })
        if changes.reads { trimReads() }

        changes.customSources = each(.source, merged.customSources, local.customSources, write: { record, source in
            guard source.id == record.id, CustomSource.isCustomID(source.id), Self.isWebURL(source.feedURL), Self.isWebURL(source.siteURL) else { return false }
            var own = source
            let existing = customSources().first { $0.id == source.id }
            own.logoFilename = existing?.logoURL == source.logoURL ? existing?.logoFilename : nil
            putCustomSource(own)
            return true
        }, delete: { id in try? db.execute("DELETE FROM custom_sources WHERE id = ?", [.text(id)]) })

        changes.smartFolders = each(.folder, merged.smartFolders, local.smartFolders, write: { record, folder in
            guard folder.id == record.id else { return false }
            putSmartFolder(folder)
            return true
        }, delete: { id in try? db.execute("DELETE FROM smart_folders WHERE id = ?", [.text(id)]) })

        changes.alerts = each(.alerts, merged.alerts, local.alerts, write: { _, settings in
            putAlertSettings(settings)
            return true
        }, delete: { _ in })

        _ = each(.setting, merged.settings, local.settings, write: { record, value in
            changes.settings[record.id] = value
            return true
        }, delete: { _ in })
        return (changes, imported)
    }

    private func storeSynced(_ article: Article, table: String, at date: Date) {
        put(article, table: table, date: date)
        indexMetadata([article])
    }

    /// The file comes from outside: only web addresses are ever stored from it.
    private static func isWebURL(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased()) && url.host() != nil }
}
