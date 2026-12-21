import Foundation

/// `http_validators` (schema v9): `ETag` / `Last-Modified` per URL. Losing a row only costs one
/// full download, so the table is safe to prune.
extension ArticleStore {
    /// Rows not refreshed for this long are dropped (listing URLs change with redesigns).
    static let validatorRetention: TimeInterval = 30 * 24 * 3600

    static func createHTTPValidatorsTable(_ db: SQLiteDatabase) throws {
        try db.transaction {
            try db.execute("""
                CREATE TABLE IF NOT EXISTS http_validators (
                    url TEXT PRIMARY KEY, etag TEXT, last_modified TEXT, updated_at REAL NOT NULL)
                """)
            // Feed validators used to live in one JSON value keyed by source.
            guard let data = try db.query("SELECT value FROM meta WHERE key = 'validators'", [], { $0.blob(0) }).first,
                  let legacy = try? JSONDecoder().decode([String: HTTPValidators].self, from: data) else { return }
            for (id, validators) in legacy {
                guard let source = NewsSource(rawValue: id), source.isBuiltIn, case .rss(let url) = source.feedKind else { continue }
                try put(validators, url: url, db: db, now: .now)
            }
            try db.execute("DELETE FROM meta WHERE key = 'validators'")
        }
    }

    private static func put(_ validators: HTTPValidators, url: URL, db: SQLiteDatabase, now: Date) throws {
        guard !validators.isEmpty else {
            try db.execute("DELETE FROM http_validators WHERE url = ?", [.text(url.absoluteString)])
            return
        }
        try db.execute("INSERT OR REPLACE INTO http_validators (url, etag, last_modified, updated_at) VALUES (?, ?, ?, ?)",
                       [.text(url.absoluteString), validators.etag.map(SQLiteDatabase.Value.text) ?? .null,
                        validators.lastModified.map(SQLiteDatabase.Value.text) ?? .null, .double(now.timeIntervalSince1970)])
    }

    public func httpValidators(for urls: [URL]) -> [URL: HTTPValidators] {
        var result: [URL: HTTPValidators] = [:]
        for url in urls {
            if let row = (try? db.query("SELECT etag, last_modified FROM http_validators WHERE url = ?", [.text(url.absoluteString)]) {
                HTTPValidators(etag: $0.text(0), lastModified: $0.text(1))
            })?.first { result[url] = row }
        }
        return result
    }

    public func storeHTTPValidators(_ validators: [URL: HTTPValidators], now: Date = .now) {
        guard !validators.isEmpty else { return }
        try? db.transaction {
            for (url, value) in validators { try Self.put(value, url: url, db: db, now: now) }
        }
    }

    func pruneHTTPValidators(now: Date) {
        try? db.execute("DELETE FROM http_validators WHERE updated_at < ?",
                        [.double(now.addingTimeInterval(-Self.validatorRetention).timeIntervalSince1970)])
    }

    // MARK: Per source (RSS feeds)

    private static func feedURL(of source: NewsSource) -> URL? {
        guard case .rss(let url) = source.feedKind else { return nil }
        return url
    }

    public func validators() -> [NewsSource: HTTPValidators] {
        let feeds = NewsSource.allCases.compactMap { source in Self.feedURL(of: source).map { (source, $0) } }
        let stored = httpValidators(for: feeds.map(\.1))
        return Dictionary(feeds.compactMap { source, url in stored[url].map { (source, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    public func storeValidators(_ validators: [NewsSource: HTTPValidators]) {
        storeHTTPValidators(Dictionary(validators.compactMap { source, value in Self.feedURL(of: source).map { ($0, value) } },
                                       uniquingKeysWith: { a, _ in a }))
    }
}
