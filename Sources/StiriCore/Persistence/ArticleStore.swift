import Foundation

/// Local persistence: offline feed cache, saved stories, reading history, read/unread state,
/// alert rules and sent-alert log, extracted article cache and HTTP validators. Everything
/// older than `retention` is pruned.
public actor ArticleStore {
    public static let retention: TimeInterval = 7 * 24 * 3600
    /// Read markers kept (most recent first); keeps the database tiny.
    public static let readLimit = 1000
    /// Sent-alert log kept for 30 days: long enough that a story never notifies twice.
    public static let sentAlertRetention: TimeInterval = 30 * 24 * 3600
    /// Schema version stored in `PRAGMA user_version`.
    static let schemaVersion = 1

    private let db: SQLiteDatabase
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(fileURL: URL) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        db = try SQLiteDatabase(path: fileURL.path(percentEncoded: false))
        try db.execute("CREATE TABLE IF NOT EXISTS articles (id TEXT PRIMARY KEY, source TEXT NOT NULL, published REAL NOT NULL, json BLOB NOT NULL)")
        try db.execute("CREATE INDEX IF NOT EXISTS articles_published ON articles(published)")
        try db.execute("CREATE TABLE IF NOT EXISTS saved (id TEXT PRIMARY KEY, date REAL NOT NULL, json BLOB NOT NULL)")
        try db.execute("CREATE TABLE IF NOT EXISTS history (id TEXT PRIMARY KEY, date REAL NOT NULL, json BLOB NOT NULL)")
        try db.execute("CREATE TABLE IF NOT EXISTS extracted (id TEXT PRIMARY KEY, date REAL NOT NULL, json BLOB NOT NULL)")
        try db.execute("CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value BLOB NOT NULL)")
        // Bylines found by enrichment; '' marks "looked, none found" so each URL is fetched at most once.
        try db.execute("CREATE TABLE IF NOT EXISTS authors (id TEXT PRIMARY KEY, author TEXT NOT NULL)")
        // Remote archive search hits opened or seen by the user: searchable later, never date-pruned.
        try db.execute("CREATE TABLE IF NOT EXISTS archive (id TEXT PRIMARY KEY, published REAL NOT NULL, seen REAL NOT NULL, json BLOB NOT NULL)")
        try Self.migrate(db)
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

    public func cachedArticles() -> [Article] {
        let cutoff = Date.now.addingTimeInterval(-Self.retention).timeIntervalSince1970
        let articles = (try? db.query("SELECT json FROM articles WHERE published >= ? ORDER BY published DESC", [.double(cutoff)]) { row in
            row.blob(0).flatMap { try? self.decoder.decode(Article.self, from: $0) }
        }) ?? []
        return applyingAuthors(articles)
    }

    // MARK: Authors

    /// Stored bylines for these ids; a value of nil means "already looked, none found".
    public func authorLookup(ids: [String]) -> [String: String?] {
        guard !ids.isEmpty else { return [:] }
        var result: [String: String?] = [:]
        for chunk in stride(from: 0, to: ids.count, by: 400).map({ Array(ids[$0..<min($0 + 400, ids.count)]) }) {
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let rows = (try? db.query("SELECT id, author FROM authors WHERE id IN (\(placeholders))", chunk.map(SQLiteDatabase.Value.text)) { row -> (String, String)? in
                guard let id = row.text(0) else { return nil }
                return (id, row.text(1) ?? "")
            }) ?? []
            for (id, author) in rows { result[id] = author.isEmpty ? String?.none : author }
        }
        return result
    }

    public func storeAuthor(_ author: String?, for id: String) {
        try? db.execute("INSERT OR REPLACE INTO authors (id, author) VALUES (?, ?)", [.text(id), .text(author ?? "")])
    }

    /// Fills `author` from enrichment results where the feed had none (or only a desk byline).
    public func applyingAuthors(_ articles: [Article]) -> [Article] {
        let lookup = authorLookup(ids: articles.map(\.id))
        guard !lookup.isEmpty else { return articles }
        return articles.map { article in
            guard let found = lookup[article.id], let name = found else { return article }
            return article.withAuthor(name)
        }
    }

    // MARK: Archive search

    /// Keeps remote search results so they are found instantly (and offline) next time.
    public func storeArchive(_ articles: [Article], limit: Int = 4000) {
        let now = Date.now.timeIntervalSince1970
        try? db.transaction {
            for article in articles {
                guard let data = try? encoder.encode(article) else { continue }
                try db.execute(
                    "INSERT OR REPLACE INTO archive (id, published, seen, json) VALUES (?, ?, ?, ?)",
                    [.text(article.id), .double(article.publishedAt.timeIntervalSince1970), .double(now), .blob(data)]
                )
            }
        }
        try? db.execute("DELETE FROM archive WHERE id NOT IN (SELECT id FROM archive ORDER BY seen DESC LIMIT \(limit))")
    }

    /// Instant local search with no date cutoff: feed cache, saved, history and the archive of
    /// earlier remote results. Diacritic- and case-insensitive over title, summary, author, source.
    public func searchLocal(_ query: SearchQuery, limit: Int = 300) -> [Article] {
        guard !query.isEmpty else { return [] }
        var seen = Set<String>()
        var matches: [Article] = []
        for table in ["articles", "saved", "history", "archive"] {
            let rows = (try? db.query("SELECT json FROM \(table)") { row in
                row.blob(0).flatMap { try? self.decoder.decode(Article.self, from: $0) }
            }) ?? []
            for article in applyingAuthors(rows) where seen.insert(article.id).inserted {
                if SearchMatcher.matches(article, query: query) { matches.append(article) }
            }
        }
        return Array(SearchMatcher.sorted(matches, query: query).prefix(limit))
    }

    /// Cached articles published on one Bucharest calendar day (feed cache, archive hits, saved,
    /// history), shown instantly while the outlets' archives load.
    public func articles(on day: CalendarDay, limit: Int = 500) -> [Article] {
        let start = day.start.timeIntervalSince1970, end = day.nextStart.timeIntervalSince1970
        var seen = Set<String>()
        var found: [Article] = []
        let decode: (SQLiteDatabase.Row) -> Article? = { row in row.blob(0).flatMap { try? self.decoder.decode(Article.self, from: $0) } }
        for table in ["articles", "archive"] {
            let rows = (try? db.query("SELECT json FROM \(table) WHERE published >= ? AND published < ?", [.double(start), .double(end)], decode)) ?? []
            for article in rows where seen.insert(article.id).inserted { found.append(article) }
        }
        for table in ["saved", "history"] {
            let rows = (try? db.query("SELECT json FROM \(table)", [], decode)) ?? []
            for article in rows where day.contains(article.publishedAt) && seen.insert(article.id).inserted { found.append(article) }
        }
        return Array(applyingAuthors(DateArchiveProvider.filter(found, to: day))
            .sorted { $0.publishedAt > $1.publishedAt }.prefix(limit))
    }

    public func upsert(_ articles: [Article]) {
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
        try? db.execute("DELETE FROM extracted WHERE date < ?", [.double(cutoff)])
        try? db.execute("DELETE FROM history WHERE date < ?", [.double(cutoff)])
        try? db.execute("DELETE FROM sent_alerts WHERE sent < ?", [.double(now.addingTimeInterval(-Self.sentAlertRetention).timeIntervalSince1970)])
        trimReads()
        // Fold the WAL back into the database and shrink it after the bulk deletes.
        try? db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    // MARK: Library

    public func savedEntries() -> [LibraryEntry] { entries(table: "saved") }
    public func historyEntries() -> [LibraryEntry] { entries(table: "history") }

    public func save(_ article: Article, at date: Date = .now) { put(article, table: "saved", date: date) }
    public func unsave(id: String) { try? db.execute("DELETE FROM saved WHERE id = ?", [.text(id)]) }
    /// Opening an article: adds it to the history and marks it read.
    public func recordRead(_ article: Article, at date: Date = .now) {
        put(article, table: "history", date: date)
        markRead(id: article.id, at: date)
    }
    public func removeFromHistory(id: String) { try? db.execute("DELETE FROM history WHERE id = ?", [.text(id)]) }
    /// Empties the history list; read markers stay so cards remain dimmed.
    public func clearHistory() { try? db.execute("DELETE FROM history") }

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
    }

    public func markUnread(id: String) {
        try? db.execute("DELETE FROM reads WHERE id = ?", [.text(id)])
    }

    /// Keeps only the newest `readLimit` read markers.
    private func trimReads() {
        try? db.execute("DELETE FROM reads WHERE id NOT IN (SELECT id FROM reads ORDER BY read DESC LIMIT \(Self.readLimit))")
    }

    // MARK: Alerts

    public func alertSettings() -> AlertSettings {
        guard let data = (try? db.query("SELECT value FROM meta WHERE key = 'alertSettings'") { $0.blob(0) })?.first,
              let settings = try? decoder.decode(AlertSettings.self, from: data) else { return AlertSettings() }
        return settings
    }

    public func storeAlertSettings(_ settings: AlertSettings) {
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
        for table in ["articles", "saved", "history", "archive"] {
            if let article = (try? db.query("SELECT json FROM \(table) WHERE id = ?", [.text(id)]) { row in
                row.blob(0).flatMap { try? self.decoder.decode(Article.self, from: $0) }
            })?.first {
                return applyingAuthors([article]).first
            }
        }
        return nil
    }

    private func entries(table: String) -> [LibraryEntry] {
        (try? db.query("SELECT json, date FROM \(table) ORDER BY date DESC") { row in
            guard let data = row.blob(0), let article = try? self.decoder.decode(Article.self, from: data) else { return nil }
            return LibraryEntry(article: article, date: Date(timeIntervalSince1970: row.double(1)))
        }) ?? []
    }

    private func put(_ article: Article, table: String, date: Date) {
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

    public func storeExtracted(_ article: ExtractedArticle, id: String) {
        guard let data = try? encoder.encode(article) else { return }
        try? db.execute(
            "INSERT OR REPLACE INTO extracted (id, date, json) VALUES (?, ?, ?)",
            [.text(id), .double(Date.now.timeIntervalSince1970), .blob(data)]
        )
    }

    // MARK: HTTP validators

    public func validators() -> [NewsSource: HTTPValidators] {
        guard let data = (try? db.query("SELECT value FROM meta WHERE key = 'validators'") { $0.blob(0) })?.first,
              let decoded = try? decoder.decode([String: HTTPValidators].self, from: data) else { return [:] }
        var result: [NewsSource: HTTPValidators] = [:]
        for (key, value) in decoded {
            if let source = NewsSource(rawValue: key) { result[source] = value }
        }
        return result
    }

    public func storeValidators(_ validators: [NewsSource: HTTPValidators]) {
        let encodable = Dictionary(uniqueKeysWithValues: validators.map { ($0.key.rawValue, $0.value) })
        guard let data = try? encoder.encode(encodable) else { return }
        try? db.execute("INSERT OR REPLACE INTO meta (key, value) VALUES ('validators', ?)", [.blob(data)])
    }
}
