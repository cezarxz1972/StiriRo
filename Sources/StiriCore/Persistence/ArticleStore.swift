import Foundation

/// Local persistence: offline feed cache, saved stories, reading history, read/unread state,
/// alert rules and sent-alert log, headline revisions, extracted article cache and HTTP validators,
/// plus the compact full-text search index (`catalog` + FTS5 `articles_fts`, see ArticleStore+Index).
///
/// The feed cache, history and rich extracted bodies follow the 7-day `retention` window. The
/// search index keeps lightweight metadata long-term, bounded by a storage cap instead of a date;
/// saved stories, alert rules and settings are never removed by automatic cleaning.
public actor ArticleStore {
    public static let retention: TimeInterval = 7 * 24 * 3600
    /// Read markers kept (most recent first; a smart folder can mark a few hundred at once).
    public static let readLimit = 3000
    /// Sent-alert log kept for 30 days: long enough that a story never notifies twice.
    public static let sentAlertRetention: TimeInterval = 30 * 24 * 3600
    /// Schema version stored in `PRAGMA user_version`.
    static let schemaVersion = 15
    /// Revision rows kept at most (newest by publication); saved stories always keep theirs.
    public static let revisionLimit = 6000
    /// Distinct headline / summary variants remembered per URL, so outlets that alternate
    /// between two versions (RSS vs listing page) never flag an update twice.
    static let variantLimit = 6

    let db: SQLiteDatabase
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    let fileURL: URL
    /// See ArticleStore+Sync.
    var syncObserver: (@Sendable () -> Void)?

    public init(fileURL: URL) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        self.fileURL = fileURL
        db = try SQLiteDatabase(path: fileURL.path(percentEncoded: false))
        // Pruned pages must actually leave the disk: incremental auto-vacuum lets maintenance
        // hand free pages back with `PRAGMA incremental_vacuum`. Switching an existing database
        // needs one VACUUM (fast: the file was small under the old 7-day cutoff).
        if db.integer("PRAGMA auto_vacuum") != 2 {
            try db.execute("PRAGMA auto_vacuum = INCREMENTAL")
            try db.execute("VACUUM")
        }
        try db.execute("CREATE TABLE IF NOT EXISTS articles (id TEXT PRIMARY KEY, source TEXT NOT NULL, published REAL NOT NULL, json BLOB NOT NULL)")
        try db.execute("CREATE INDEX IF NOT EXISTS articles_published ON articles(published)")
        try db.execute("CREATE TABLE IF NOT EXISTS saved (id TEXT PRIMARY KEY, date REAL NOT NULL, json BLOB NOT NULL)")
        try db.execute("CREATE TABLE IF NOT EXISTS history (id TEXT PRIMARY KEY, date REAL NOT NULL, json BLOB NOT NULL)")
        try db.execute("CREATE TABLE IF NOT EXISTS extracted (id TEXT PRIMARY KEY, date REAL NOT NULL, json BLOB NOT NULL)")
        try db.execute("CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value BLOB NOT NULL)")
        // Bylines found by enrichment; '' marks "looked, none found" so each URL is fetched at most once.
        try db.execute("CREATE TABLE IF NOT EXISTS authors (id TEXT PRIMARY KEY, author TEXT NOT NULL)")
        try Self.migrate(db)
        // Bylines known from enrichment or cached Reader extractions always reach the search index.
        Self.syncAuthorIndex(db)
    }

    /// Additive migrations keyed on `PRAGMA user_version`; existing rows are never touched.
    private static func migrate(_ db: SQLiteDatabase) throws {
        let version = (try db.query("PRAGMA user_version") { Int($0.double(0)) }).first ?? 0
        if version < 1 {
            // v1: read/unread markers per canonical URL and the alert deduplication log.
            try db.transaction {
                try db.execute("CREATE TABLE IF NOT EXISTS reads (id TEXT PRIMARY KEY, read REAL NOT NULL)")
                try db.execute("CREATE INDEX IF NOT EXISTS reads_read ON reads(read)")
                try db.execute("CREATE TABLE IF NOT EXISTS sent_alerts (id TEXT PRIMARY KEY, sent REAL NOT NULL)")
                // Everything already in the reading history counts as read.
                try db.execute("INSERT OR IGNORE INTO reads (id, read) SELECT id, date FROM history")
            }
        }
        if version < 2 {
            // v2: headline / summary revision tracking per canonical URL. Additive only:
            // feeds, saved items, read history and alert rules are untouched.
            try db.transaction {
                try db.execute("""
                    CREATE TABLE IF NOT EXISTS revisions (
                        id TEXT PRIMARY KEY, published REAL NOT NULL,
                        title TEXT NOT NULL, summary TEXT NOT NULL,
                        title_keys TEXT NOT NULL, summary_keys TEXT NOT NULL,
                        previous_title TEXT, previous_summary TEXT, updated REAL)
                    """)
                try db.execute("CREATE INDEX IF NOT EXISTS revisions_published ON revisions(published)")
            }
        }
        if version < 3 {
            // v3: compact full-text index. Additive: feeds, saved items, read history, revisions
            // and alert rules are untouched; the old `archive` table is folded into the index.
            try migrateToSearchIndex(db)
        }
        if version < 4 {
            // v4: when each URL was inspected for a byline, so it is fetched at most once across
            // launches (a row with author '' means "looked, none found"). Additive only.
            try addAuthorCheckedColumn(db)
        }
        if version < 5 {
            // v5: date certainty. Index rows whose "publication date" was really the moment a
            // dateless listing card was found are marked unknown (re-read, never "chiar acum").
            try markFabricatedDates(db)
        }
        if version < 6 {
            // v6: user-added RSS / Atom sources. Additive: no existing row changes, and the six
            // built-in outlets keep their ids.
            try createCustomSourcesTable(db)
        }
        if version < 10 {
            // Versions 7 and 8 were numbered twice: a build of Dec 20 used them for its indexes and
            // date repair, the main line for body revisions and smart folders. A database at 7, 8 or
            // 9 may therefore lack either half, so v10 runs every step since v6. Each one checks
            // what is already there, and none removes or replaces a user's rows.
            //
            // Body-text revisions: two nullable columns on `revisions`.
            try addBodyRevisionColumns(db)
            // „Dosare inteligente" definitions.
            try createSmartFoldersTable(db)
            // Conditional-request values per URL (feed validators move here from `meta`), the
            // entity index of „Dosare" and the sync clock.
            try createHTTPValidatorsTable(db)
            try createEntityTables(db)
            try createSyncStateTable(db)
            // Indexes for the library lists, per-outlet counts and cleanup, and the word list used
            // for mid-word search.
            try addQueryIndexes(db)
            // Days that were read from a headline ("de la 1 ianuarie 2027") and teasers stored with
            // raw entities ("c&acirc;t").
            try repairListingFacts(db)
        }
        if version < 11 {
            // v11: Digi24 times that were really the last edit.
            try reopenEditStampedDates(db)
        }
        if version < 12 {
            // v12: which indexed stories carry a video, and how long it is ("Doar video"). Two
            // nullable columns; nothing is removed or rewritten.
            try addVideoColumns(db)
        }
        if version < 13 {
            // v13: the part of stirileprotv.ro a story belongs to, and the past days already read
            // whole. One nullable column and one table; nothing is removed but a label that had
            // been taken for a reporter's name.
            try addArchiveColumns(db)
            try removeDateBylines(db)
            try removeSectionBylines(db)
            try forgetKanalDDays(db)
        }
        if version < 14 {
            // v14: which journalists have a page on an outlet's site. One table; nothing is removed.
            try createAuthorPagesTable(db)
        }
        if version < 15 {
            // v15: HotNews pictures taken from the card beside the story's own.
            try dropNeighbourPictures(db)
        }
        if version < schemaVersion {
            try db.execute("PRAGMA user_version = \(schemaVersion)")
        }
    }

    /// Current schema version (tests / diagnostics).
    public func userVersion() -> Int {
        (try? db.query("PRAGMA user_version") { Int($0.double(0)) })?.first ?? 0
    }

    /// Default location: ~/Library/Application Support/StiriRO/stiri.sqlite
    public static func defaultURL() -> URL {
        URL.applicationSupportDirectory.appending(path: "StiriRO/stiri.sqlite")
    }

    // MARK: Feed cache

    public func cachedArticles(now: Date = .now) -> [Article] {
        let cutoff = now.addingTimeInterval(-Self.retention).timeIntervalSince1970
        let articles = (try? db.query("SELECT json FROM articles WHERE published >= ? ORDER BY published DESC", [.double(cutoff)]) { row in
            row.blob(0).flatMap { try? self.decoder.decode(Article.self, from: $0) }
        }) ?? []
        return applyingRevisions(applyingAuthors(articles))
    }

    // MARK: Revisions ("ACTUALIZAT")

    private struct RevisionRow {
        var published: Double
        var title: String
        var summary: String
        var titleKeys: [String]
        var summaryKeys: [String]
        var previousTitle: String?
        var previousSummary: String?
        var updated: Double?
    }

    private func revisionRow(id: String) -> RevisionRow? {
        (try? db.query(
            "SELECT published, title, summary, title_keys, summary_keys, previous_title, previous_summary, updated FROM revisions WHERE id = ?",
            [.text(id)]
        ) { row in
            RevisionRow(
                published: row.double(0), title: row.text(1) ?? "", summary: row.text(2) ?? "",
                titleKeys: Self.splitKeys(row.text(3)), summaryKeys: Self.splitKeys(row.text(4)),
                previousTitle: row.text(5), previousSummary: row.text(6),
                updated: row.isNull(7) ? nil : row.double(7)
            )
        })?.first
    }

    private static func splitKeys(_ text: String?) -> [String] {
        (text ?? "").split(separator: "\n").map(String.init)
    }

    private static func remember(_ key: String, in keys: inout [String]) {
        guard !key.isEmpty, !keys.contains(key) else { return }
        keys.append(key)
        if keys.count > variantLimit { keys.removeFirst(keys.count - variantLimit) }
    }

    /// Compares freshly fetched articles with the version last stored for the same canonical URL,
    /// records meaningful headline / summary edits, and returns the articles with
    /// `previousTitle`, `previousSummary` and `contentUpdatedAt` filled in.
    @discardableResult
    public func trackRevisions(_ articles: [Article], now: Date = .now) -> [Article] {
        try? db.transaction {
            var handled = Set<String>()
            for article in articles where handled.insert(article.id).inserted {
                let titleKey = RevisionDetector.key(article.title)
                let summaryKey = RevisionDetector.key(article.summary)
                guard var row = revisionRow(id: article.id) else {
                    try db.execute(
                        "INSERT INTO revisions (id, published, title, summary, title_keys, summary_keys) VALUES (?, ?, ?, ?, ?, ?)",
                        [.text(article.id), .double(article.publishedAt.timeIntervalSince1970), .text(article.title),
                         .text(article.summary), .text(titleKey), .text(summaryKey)]
                    )
                    continue
                }
                // A known variant (e.g. the listing page's wording) is never an update.
                let titleChanged = !titleKey.isEmpty && !row.titleKeys.contains(titleKey)
                    && RevisionDetector.isMeaningfulTitleChange(from: HTMLText.plainText(row.title), to: article.title)
                let summaryChanged = !summaryKey.isEmpty && !row.summaryKeys.contains(summaryKey)
                    && RevisionDetector.isMeaningfulSummaryChange(from: HTMLText.plainText(row.summary), to: article.summary)
                if titleChanged { row.previousTitle = row.title }
                if summaryChanged { row.previousSummary = row.summary }
                if titleChanged || summaryChanged { row.updated = now.timeIntervalSince1970 }
                Self.remember(titleKey, in: &row.titleKeys)
                Self.remember(summaryKey, in: &row.summaryKeys)
                if !titleKey.isEmpty { row.title = article.title }
                if !summaryKey.isEmpty { row.summary = article.summary }
                row.published = article.publishedAt.timeIntervalSince1970
                try db.execute(
                    """
                    UPDATE revisions SET published = ?, title = ?, summary = ?, title_keys = ?, summary_keys = ?,
                        previous_title = ?, previous_summary = ?, updated = ? WHERE id = ?
                    """,
                    [.double(row.published), .text(row.title), .text(row.summary),
                     .text(row.titleKeys.joined(separator: "\n")), .text(row.summaryKeys.joined(separator: "\n")),
                     row.previousTitle.map(SQLiteDatabase.Value.text) ?? .null,
                     row.previousSummary.map(SQLiteDatabase.Value.text) ?? .null,
                     row.updated.map(SQLiteDatabase.Value.double) ?? .null,
                     .text(article.id)]
                )
            }
        }
        return applyingRevisions(articles)
    }

    /// Fills the revision fields from the store (clearing stale ones), for any copy of an article.
    public func applyingRevisions(_ articles: [Article]) -> [Article] {
        guard !articles.isEmpty else { return articles }
        let ids = Array(Set(articles.map(\.id)))
        var found: [String: (title: String?, summary: String?, updated: Date?, bodyUpdated: Date?)] = [:]
        for chunk in stride(from: 0, to: ids.count, by: 400).map({ Array(ids[$0..<min($0 + 400, ids.count)]) }) {
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let rows = (try? db.query(
                """
                SELECT id, previous_title, previous_summary, updated, body_updated_at FROM revisions
                WHERE (updated IS NOT NULL OR (body_updated_at IS NOT NULL AND previous_body_text IS NOT NULL))
                    AND id IN (\(placeholders))
                """,
                chunk.map(SQLiteDatabase.Value.text)
            ) { row -> (String, String?, String?, Date?, Date?)? in
                guard let id = row.text(0) else { return nil }
                return (id, row.text(1), row.text(2),
                        row.isNull(3) ? nil : Date(timeIntervalSince1970: row.double(3)),
                        row.isNull(4) ? nil : Date(timeIntervalSince1970: row.double(4)))
            }) ?? []
            for (id, title, summary, date, body) in rows { found[id] = (title, summary, date, body) }
        }
        return articles.map { article in
            var copy = article
            copy.previousTitle = nil
            copy.previousSummary = nil
            copy.contentUpdatedAt = nil
            copy.bodyUpdatedAt = nil
            guard let revision = found[article.id] else { return copy }
            // Never show a "previous" version identical to what is displayed now.
            if let title = revision.title, RevisionDetector.key(title) != RevisionDetector.key(article.title) { copy.previousTitle = title }
            if let summary = revision.summary, RevisionDetector.key(summary) != RevisionDetector.key(article.summary) {
                copy.previousSummary = summary
            }
            var dates: [Date] = []
            if copy.previousTitle != nil || copy.previousSummary != nil, let updated = revision.updated { dates.append(updated) }
            if let body = revision.bodyUpdated {
                copy.bodyUpdatedAt = body
                dates.append(body)
            }
            copy.contentUpdatedAt = dates.max()
            return copy
        }
    }

    // MARK: Archive search

    /// Keeps remote search results (lightweight metadata only) in the search index so they are
    /// found instantly, and offline, next time.
    public func storeArchive(_ articles: [Article]) {
        indexMetadata(articles)
    }

    /// Date-archive results: rows with a real headline are stored (or refreshed); rows whose
    /// headline is still a URL-slug placeholder are only added when the index does not know the
    /// URL yet, so they never overwrite a real headline from a feed or an earlier visit.
    public func storeDayArchive(_ articles: [Article]) {
        let real = articles.filter { !$0.isPlaceholderTitle }
        let placeholders = articles.filter(\.isPlaceholderTitle)
        indexMetadata(real)
        guard !placeholders.isEmpty else { return }
        var known = Set<String>()
        let ids = placeholders.map(\.id)
        for chunk in stride(from: 0, to: ids.count, by: 400).map({ Array(ids[$0..<min($0 + 400, ids.count)]) }) {
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let rows = (try? db.query("SELECT id FROM catalog WHERE id IN (\(marks))", chunk.map(SQLiteDatabase.Value.text)) { $0.text(0) }) ?? []
            known.formUnion(rows.compactMap { $0 })
        }
        indexMetadata(placeholders.filter { !known.contains($0.id) })
    }

    /// Instant local search with no date cutoff over the whole index (feed cache, saved,
    /// history, earlier remote hits, cached bodies). See `searchIndex` for paging and snippets.
    public func searchLocal(_ query: SearchQuery, limit: Int = 300, offset: Int = 0) -> [Article] {
        searchIndex(query, limit: limit, offset: offset).map(\.article)
    }

    /// Cached articles published on one Bucharest calendar day (feed cache, archive hits, saved,
    /// history), shown instantly while the outlets' archives load.
    public func articles(on day: CalendarDay, limit: Int = 500) -> [Article] {
        let start = day.start.timeIntervalSince1970, end = day.nextStart.timeIntervalSince1970
        var seen = Set<String>()
        var found: [Article] = []
        let decode: (SQLiteDatabase.Row) -> Article? = { row in row.blob(0).flatMap { try? self.decoder.decode(Article.self, from: $0) } }
        // Saved and opened stories are always in `catalog` too (the storage cap spares them).
        for table in ["articles", "catalog"] {
            let rows = (try? db.query("SELECT json FROM \(table) WHERE published >= ? AND published < ? LIMIT 5000", [.double(start), .double(end)], decode)) ?? []
            for article in rows where seen.insert(article.id).inserted { found.append(article) }
        }
        return Array(applyingRevisions(applyingAuthors(DateArchiveProvider.filter(found, to: day)))
            .sorted { $0.publishedAt > $1.publishedAt }.prefix(limit))
    }

    public func upsert(_ articles: [Article]) {
        let articles = settlingDates(articles)
        indexMetadata(articles)
        try? db.transaction {
            for article in articles {
                guard let data = try? encoder.encode(article) else { continue }
                try db.execute(
                    "INSERT OR REPLACE INTO articles (id, source, published, json) VALUES (?, ?, ?, ?)",
                    [.text(article.id), .text(article.source.rawValue), .double(article.publishedAt.timeIntervalSince1970), .blob(data)]
                )
            }
        }
    }

    /// Deletes cached feed items and extracted bodies older than the retention window.
    /// Saved stories are kept; history follows the same 7-day window.
    public func prune(now: Date = .now) {
        let cutoff = now.addingTimeInterval(-Self.retention).timeIntervalSince1970
        try? db.execute("DELETE FROM articles WHERE published < ?", [.double(cutoff)])
        // Rich bodies of saved stories stay for offline reading.
        try? db.execute("DELETE FROM extracted WHERE date < ? AND id NOT IN (SELECT id FROM saved)", [.double(cutoff)])
        try? db.execute("DELETE FROM history WHERE date < ?", [.double(cutoff)])
        // Revision metadata follows the feed cache, except for saved stories.
        try? db.execute("DELETE FROM revisions WHERE published < ? AND id NOT IN (SELECT id FROM saved)", [.double(cutoff)])
        try? db.execute("""
            DELETE FROM revisions WHERE id IN (SELECT id FROM revisions ORDER BY published DESC LIMIT -1 OFFSET \(Self.revisionLimit))
                AND id NOT IN (SELECT id FROM saved)
            """)
        // "Looked, no byline" markers outlive the feed by far (only recent articles are ever
        // queued); found bylines stay, since they feed author search.
        try? db.execute("DELETE FROM authors WHERE author = '' AND checked > 0 AND checked < ?",
                        [.double(now.addingTimeInterval(-Self.sentAlertRetention).timeIntervalSince1970)])
        try? db.execute("DELETE FROM sent_alerts WHERE sent < ?", [.double(now.addingTimeInterval(-Self.sentAlertRetention).timeIntervalSince1970)])
        trimReads()
        pruneSyncState(now: now)
        pruneHTTPValidators(now: now)
        pruneAuthorPages(now: now)
        // Plain-text bodies of unsaved articles: rolling 7 days / 150 articles.
        pruneBodies(now: now)
        // Body-text revision snapshots follow the same bound; saved stories keep theirs.
        pruneBodyRevisions(now: now)
        // Fold the WAL back into the database and shrink it after the bulk deletes.
        try? db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    // MARK: Library

    public func savedEntries() -> [LibraryEntry] { entries(table: "saved") }
    public func historyEntries() -> [LibraryEntry] { entries(table: "history") }

    public func save(_ article: Article, at date: Date = .now) {
        put(article, table: "saved", date: date)
        indexMetadata([article])
        // Saved stories keep their full text searchable permanently.
        if let extracted = extracted(id: article.id) { indexBody(extracted, for: article) }
        noteChange(.saved, article.id)
    }
    public func unsave(id: String) {
        let date = rowDate(id: id, table: "saved")
        try? db.execute("DELETE FROM saved WHERE id = ?", [.text(id)])
        noteDeletion(.saved, id, of: date)
    }
    /// Opening an article: adds it to the history and marks it read.
    public func recordRead(_ article: Article, at date: Date = .now) {
        put(article, table: "history", date: date)
        indexMetadata([article])
        noteChange(.history, article.id)
        markRead(id: article.id, at: date)
    }
    public func removeFromHistory(id: String) {
        let date = rowDate(id: id, table: "history")
        try? db.execute("DELETE FROM history WHERE id = ?", [.text(id)])
        noteDeletion(.history, id, of: date)
    }
    /// Empties the history list; read markers stay so cards remain dimmed.
    public func clearHistory() {
        let dates = (try? db.query("SELECT id, date FROM history") { row in row.text(0).map { ($0, Date(timeIntervalSince1970: row.double(1))) } }) ?? []
        try? db.transaction {
            try db.execute("DELETE FROM history")
            for (id, date) in dates { noteDeletion(.history, id, of: date, notify: false) }
        }
        syncObserver?()
    }

    private func rowDate(id: String, table: String) -> Date? {
        (try? db.query("SELECT date FROM \(table) WHERE id = ?", [.text(id)]) { Date(timeIntervalSince1970: $0.double(0)) })?.first
    }

    // MARK: Read / unread

    /// Canonical URLs of articles marked read (at most `readLimit`).
    public func readIDs() -> Set<String> {
        Set((try? db.query("SELECT id FROM reads") { $0.text(0) }) ?? [])
    }

    public func readDate(id: String) -> Date? {
        (try? db.query("SELECT read FROM reads WHERE id = ?", [.text(id)]) { Date(timeIntervalSince1970: $0.double(0)) })?.first
    }

    public func markRead(id: String, at date: Date = .now) {
        try? db.execute("INSERT OR REPLACE INTO reads (id, read) VALUES (?, ?)", [.text(id), .double(date.timeIntervalSince1970)])
        trimReads()
        noteChange(.read, id)
    }

    public func markUnread(id: String) {
        let date = readDate(id: id)
        try? db.execute("DELETE FROM reads WHERE id = ?", [.text(id)])
        noteDeletion(.read, id, of: date)
    }

    /// Keeps only the newest `readLimit` read markers.
    func trimReads() {
        try? db.execute("DELETE FROM reads WHERE id IN (SELECT id FROM reads ORDER BY read DESC LIMIT -1 OFFSET \(Self.readLimit))")
    }

    // MARK: Alerts

    public func alertSettings() -> AlertSettings {
        guard let data = (try? db.query("SELECT value FROM meta WHERE key = 'alertSettings'") { $0.blob(0) })?.first,
              let settings = try? decoder.decode(AlertSettings.self, from: data) else { return AlertSettings() }
        return settings
    }

    /// Storing the rules already stored (after a launch or a sync) is not a change.
    public func storeAlertSettings(_ settings: AlertSettings) {
        guard settings != alertSettings() else { return }
        putAlertSettings(settings)
        noteChange(.alerts, SyncPayload.alertsID)
    }

    func putAlertSettings(_ settings: AlertSettings) {
        guard let data = try? encoder.encode(settings) else { return }
        try? db.execute("INSERT OR REPLACE INTO meta (key, value) VALUES ('alertSettings', ?)", [.blob(data)])
    }

    /// Records `ids` as notified and returns only those never notified before, in input
    /// order: the same canonical URL can never produce two notifications.
    public func claimUnsentAlerts(_ ids: [String], at date: Date = .now) -> [String] {
        var claimed: [String] = []
        try? db.transaction {
            for id in ids where !claimed.contains(id) {
                let exists = (try db.query("SELECT 1 FROM sent_alerts WHERE id = ?", [.text(id)]) { _ in true }).first ?? false
                guard !exists else { continue }
                try db.execute("INSERT INTO sent_alerts (id, sent) VALUES (?, ?)", [.text(id), .double(date.timeIntervalSince1970)])
                claimed.append(id)
            }
        }
        return claimed
    }

    /// Ids among `ids` already notified (read-only check).
    public func sentAlertIDs(among ids: [String]) -> Set<String> {
        Set(ids.filter { id in
            ((try? db.query("SELECT 1 FROM sent_alerts WHERE id = ?", [.text(id)]) { _ in true })?.first) ?? false
        })
    }

    /// Any stored copy of an article (feed cache, archive, saved, history), e.g. to open a
    /// notification's story after a relaunch.
    public func article(id: String) -> Article? {
        for table in ["articles", "saved", "history", "catalog"] {
            if let article = (try? db.query("SELECT json FROM \(table) WHERE id = ?", [.text(id)]) { row in
                row.blob(0).flatMap { try? self.decoder.decode(Article.self, from: $0) }
            })?.first {
                return applyingRevisions(applyingAuthors([article])).first
            }
        }
        return nil
    }

    private func entries(table: String) -> [LibraryEntry] {
        let entries: [LibraryEntry] = (try? db.query("SELECT json, date FROM \(table) ORDER BY date DESC") { row in
            guard let data = row.blob(0), let article = try? self.decoder.decode(Article.self, from: data) else { return nil }
            return LibraryEntry(article: article, date: Date(timeIntervalSince1970: row.double(1)))
        }) ?? []
        let revised = Dictionary(applyingRevisions(settlingDates(entries.map(\.article))).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return entries.map { LibraryEntry(article: revised[$0.article.id] ?? $0.article, date: $0.date) }
    }

    func put(_ article: Article, table: String, date: Date) {
        guard let data = try? encoder.encode(article) else { return }
        try? db.execute(
            "INSERT OR REPLACE INTO \(table) (id, date, json) VALUES (?, ?, ?)",
            [.text(article.id), .double(date.timeIntervalSince1970), .blob(data)]
        )
    }

    // MARK: Extracted article cache

    public func extracted(id: String) -> ExtractedArticle? {
        (try? db.query("SELECT json FROM extracted WHERE id = ?", [.text(id)]) { row in
            row.blob(0).flatMap { try? self.decoder.decode(ExtractedArticle.self, from: $0) }
        })?.first
    }

    /// Caches the extracted article and indexes its plain text for full-text search.
    /// A re-extraction whose body text changed meaningfully archives the prior text as the
    /// article's body revision ("ACTUALIZAT", full text diff) before the new text replaces it.
    public func storeExtracted(_ extracted: ExtractedArticle, for article: Article, now: Date = .now) {
        // A copy made by an older extractor, or restored from a backup, differs because the
        // reading differs: that is not an edit by the newsroom.
        let isComparable = self.extracted(id: article.id)?.isCurrentFormat ?? true
        let previous = isComparable ? storedBodyText(id: article.id) : nil
        storeExtracted(extracted, id: article.id, at: now)
        indexBody(extracted, for: article, now: now)
        if let previous {
            captureBodyRevision(for: article, previous: previous, current: Self.plainText(of: extracted), now: now)
        }
    }

    public func storeExtracted(_ article: ExtractedArticle, id: String, at date: Date = .now) {
        guard let data = try? encoder.encode(article) else { return }
        try? db.execute(
            "INSERT OR REPLACE INTO extracted (id, date, json) VALUES (?, ?, ?)",
            [.text(id), .double(date.timeIntervalSince1970), .blob(data)]
        )
    }

    /// When the cached extraction of a URL was made (nil when none is cached).
    public func extractedDate(id: String) -> Date? {
        (try? db.query("SELECT date FROM extracted WHERE id = ?", [.text(id)]) { Date(timeIntervalSince1970: $0.double(0)) })?.first
    }

}
