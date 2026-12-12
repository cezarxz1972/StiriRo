import Foundation

/// Local persistence: offline feed cache, saved stories, reading history, extracted
/// article cache and HTTP validators. Everything older than `retention` is pruned.
public actor ArticleStore {
    public static let retention: TimeInterval = 7 * 24 * 3600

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
    }

    /// Default location: ~/Library/Application Support/StiriRO/stiri.sqlite
    public static func defaultURL() -> URL {
        URL.applicationSupportDirectory.appending(path: "StiriRO/stiri.sqlite")
    }

    // MARK: Feed cache

    public func cachedArticles() -> [Article] {
        let cutoff = Date.now.addingTimeInterval(-Self.retention).timeIntervalSince1970
        return (try? db.query("SELECT json FROM articles WHERE published >= ? ORDER BY published DESC", [.double(cutoff)]) { row in
            row.blob(0).flatMap { try? self.decoder.decode(Article.self, from: $0) }
        }) ?? []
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
    }

    // MARK: Library

    public func savedEntries() -> [LibraryEntry] { entries(table: "saved") }
    public func historyEntries() -> [LibraryEntry] { entries(table: "history") }

    public func save(_ article: Article, at date: Date = .now) { put(article, table: "saved", date: date) }
    public func unsave(id: String) { try? db.execute("DELETE FROM saved WHERE id = ?", [.text(id)]) }
    public func recordRead(_ article: Article, at date: Date = .now) { put(article, table: "history", date: date) }
    public func clearHistory() { try? db.execute("DELETE FROM history") }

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
