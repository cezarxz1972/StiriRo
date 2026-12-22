import Foundation

public struct BackupImportResult: Sendable, Equatable {
    public var savedAdded = 0
    /// Already saved here (their missing offline text is still filled in).
    public var savedKept = 0
    public var sourcesAdded = 0
    public var readsAdded = 0
    public var foldersAdded = 0
    /// Backup source id → id on this computer (a feed already added keeps its local id).
    public var sourceIDs: [String: String] = [:]

    public init() {}
}

/// Backup export / import. See `NewsBackup` and docs/BACKUP-FORMAT.md.
extension ArticleStore {
    /// Everything the database holds for a backup; `settings` come from the app.
    public func backup(settings: NewsBackup.Settings, now: Date = .now) -> NewsBackup {
        let saved = savedEntries().map { entry in
            NewsBackup.SavedArticle(applyingAuthors([entry.article]).first ?? entry.article, savedAt: entry.date,
                                    extracted: extracted(id: entry.id).flatMap { $0.method == .feedSummary ? nil : $0 })
        }
        let reads = (try? db.query("SELECT id, read FROM reads ORDER BY read DESC LIMIT \(NewsBackup.readHistoryLimit)") { row in
            row.text(0).map { NewsBackup.ReadMark(url: $0, readAt: Date(timeIntervalSince1970: row.double(1))) }
        }) ?? []
        return NewsBackup(exportedAt: now, settings: settings, alerts: NewsBackup.Alerts(alertSettings()),
                          customSources: customSources().map(NewsBackup.Source.init), savedArticles: saved, readHistory: reads, smartFolders: smartFolders())
    }

    /// Applies a decoded backup in one transaction: all of it or none. Existing saved articles,
    /// their dates and their text are kept; search finds restored articles at once. A restore is a
    /// change made by the user: it outlives deletions made here before it, on every synced Mac.
    public func importBackup(_ backup: NewsBackup, mode: BackupImportMode, now: Date = .now) throws -> BackupImportResult {
        guard isHealthy() else { throw BackupError.database }
        var result = BackupImportResult()
        do {
            try db.transaction {
                try importSources(backup.customSources, mode: mode, now: now, into: &result)
                try importSaved(backup.savedArticles, now: now, into: &result)
                for mark in backup.readHistory.prefix(NewsBackup.readHistoryLimit) {
                    guard let url = URL(string: mark.url), BackupCodec.isWeb(url) else { continue }
                    let id = URLCanonicalizer.canonical(url)
                    var readAt = min(mark.readAt, now)
                    if db.integer("SELECT count(*) FROM reads WHERE id = ?", [.text(id)]) == 0 {
                        result.readsAdded += 1
                        readAt = afterDeletion(.read, id, readAt)
                        noteChange(.read, id, notify: false)
                    }
                    try db.execute("INSERT INTO reads (id, read) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET read = max(read, excluded.read)",
                                   [.text(id), .double(readAt.timeIntervalSince1970)])
                }
                trimReads()
                importFolders(backup.smartFolders ?? [], mode: mode, into: &result)
            }
        } catch {
            // The registry mirrors the table: undo what the failed import registered.
            CustomSourceRegistry.shared.replaceAll(customSources())
            throw BackupError.database
        }
        syncObserver?()
        return result
    }

    /// Rows that carry their own date must be newer than a deletion made here, or the next sync
    /// would delete them again.
    private func afterDeletion(_ kind: SyncKind, _ id: String, _ date: Date) -> Date {
        syncDate(kind, id).map { max(date, $0.addingTimeInterval(0.001)) } ?? date
    }

    private func importFolders(_ folders: [SmartFolder], mode: BackupImportMode, into result: inout BackupImportResult) {
        func filters(_ folder: SmartFolder) -> SmartFolder {
            SmartFolder(id: "", name: folder.name, icon: "", query: folder.query, authorFilter: folder.author, sourceIDs: folder.sourceIDs.sorted(),
                        categories: folder.categories.sorted(), createdAt: .distantPast)
        }
        var local = smartFolders()
        for item in folders {
            var folder = item
            folder.sourceIDs = item.sourceIDs.map { result.sourceIDs[$0] ?? $0 }
            guard !folder.id.isEmpty, !folder.isEmpty else { continue }
            if local.contains(where: { $0.id == folder.id }) {
                guard mode == .replaceSettings else { continue }
            } else {
                // The same folder made by hand on both computers.
                guard !local.contains(where: { filters($0) == filters(folder) }) else { continue }
                folder.sortOrder = nextSmartFolderOrder()
                result.foldersAdded += 1
            }
            local.append(folder)
            putSmartFolder(folder)
            noteChange(.folder, folder.id, notify: false)
        }
    }

    private func importSources(_ sources: [NewsBackup.Source], mode: BackupImportMode, now: Date, into result: inout BackupImportResult) throws {
        var local = customSources()
        for (offset, item) in sources.enumerated() {
            let key = FeedDiscovery.canonicalKey(item.feedURL)
            if let index = local.firstIndex(where: { FeedDiscovery.canonicalKey($0.feedURL) == key }) {
                let existing = local[index]
                result.sourceIDs[item.id] = existing.id
                guard mode == .replaceSettings else { continue }
                var updated = item.customSource(id: existing.id, addedAt: existing.addedAt)
                updated.logoFilename = existing.logoFilename
                local[index] = updated
                try writeCustomSource(updated)
            } else {
                let taken = Set(local.map(\.id))
                let id = taken.contains(item.id) ? CustomSource.makeID(siteURL: item.siteURL, existing: taken) : item.id
                // A moment apart, so the file's order is kept in the sidebar.
                let source = item.customSource(id: id, addedAt: now.addingTimeInterval(Double(offset) / 1_000))
                result.sourceIDs[item.id] = id
                result.sourcesAdded += 1
                local.append(source)
                try writeCustomSource(source)
            }
        }
    }

    private func writeCustomSource(_ source: CustomSource) throws {
        try Self.upsert(source, db: db)
        noteChange(.source, source.id, notify: false)
        // Known before its articles are indexed: the index stores the outlet's name.
        CustomSourceRegistry.shared.upsert(source)
    }

    private func importSaved(_ items: [NewsBackup.SavedArticle], now: Date, into result: inout BackupImportResult) throws {
        var handled = Set<String>()
        for item in items {
            guard let article = item.article(sourceIDs: result.sourceIDs), handled.insert(article.id).inserted else { continue }
            let id = SQLiteDatabase.Value.text(article.id)
            if db.integer("SELECT count(*) FROM saved WHERE id = ?", [id]) > 0 {
                result.savedKept += 1
            } else {
                let savedAt = afterDeletion(.saved, article.id, min(item.savedAt, now))
                try db.execute("INSERT INTO saved (id, date, json) VALUES (?, ?, ?)",
                               [id, .double(savedAt.timeIntervalSince1970), .blob(try encoder.encode(article))])
                noteChange(.saved, article.id, notify: false)
                result.savedAdded += 1
            }
            if db.integer("SELECT count(*) FROM catalog WHERE id = ?", [id]) == 0 {
                try Self.upsertMetadata(article, db: db, seen: now.timeIntervalSince1970)
            }
            if let author = article.author {
                try db.execute("INSERT INTO authors (id, author, checked) VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET author = excluded.author WHERE author = ''",
                               [id, .text(author), .double(now.timeIntervalSince1970)])
            }
            guard let content = item.extracted else { continue }
            if db.integer("SELECT count(*) FROM extracted WHERE id = ?", [id]) == 0 {
                try db.execute("INSERT INTO extracted (id, date, json) VALUES (?, ?, ?)",
                               [id, .double(now.timeIntervalSince1970), .blob(try encoder.encode(content))])
            }
            let text = Self.plainText(of: content)
            try db.execute("UPDATE catalog SET body_text = ?, body_norm = ?, body_at = ? WHERE id = ? AND body_at IS NULL",
                           [.text(text), .text(Self.norm(text)), .double(now.timeIntervalSince1970), id])
        }
    }
}
