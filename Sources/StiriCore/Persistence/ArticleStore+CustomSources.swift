import Foundation

/// Custom RSS / Atom source definitions (schema v6, `custom_sources`). Articles of a custom
/// source live in the same tables as everything else (`articles`, `catalog` + `articles_fts`,
/// `saved`, `history`, `authors`), keyed by the source id `custom:<slug>`, so they follow the
/// same storage cap and periodic cleanup.
extension ArticleStore {
    static func createCustomSourcesTable(_ db: SQLiteDatabase) throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS custom_sources (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                feed_url TEXT NOT NULL,
                site_url TEXT NOT NULL,
                logo_url TEXT,
                logo_filename TEXT,
                accent_hex TEXT NOT NULL,
                is_wordpress INTEGER NOT NULL DEFAULT 0,
                is_enabled INTEGER NOT NULL DEFAULT 1,
                added_at REAL NOT NULL)
            """)
    }

    /// Every custom source, oldest first.
    public func customSources() -> [CustomSource] {
        (try? db.query("""
            SELECT id, name, feed_url, site_url, logo_url, logo_filename, accent_hex, is_wordpress, is_enabled, added_at
            FROM custom_sources ORDER BY added_at, id
            """) { row -> CustomSource? in
            guard let id = row.text(0), CustomSource.isCustomID(id), let name = row.text(1),
                  let feed = row.text(2).flatMap(URL.init(string:)), let site = row.text(3).flatMap(URL.init(string:)) else { return nil }
            return CustomSource(id: id, name: name, feedURL: feed, siteURL: site,
                                logoURL: row.text(4).flatMap(URL.init(string:)), logoFilename: row.text(5),
                                accentHex: row.text(6), isWordPress: row.double(7) != 0, isEnabled: row.double(8) != 0,
                                addedAt: Date(timeIntervalSince1970: row.double(9)))
        }) ?? []
    }

    /// Inserts or updates one source (all fields).
    public func upsertCustomSource(_ source: CustomSource) {
        putCustomSource(source)
        noteChange(.source, source.id)
    }

    func putCustomSource(_ source: CustomSource) { try? Self.upsert(source, db: db) }

    static func upsert(_ source: CustomSource, db: SQLiteDatabase) throws {
        try db.execute("""
            INSERT INTO custom_sources (id, name, feed_url, site_url, logo_url, logo_filename, accent_hex, is_wordpress, is_enabled, added_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET name = excluded.name, feed_url = excluded.feed_url, site_url = excluded.site_url,
                logo_url = excluded.logo_url, logo_filename = excluded.logo_filename, accent_hex = excluded.accent_hex,
                is_wordpress = excluded.is_wordpress, is_enabled = excluded.is_enabled
            """,
            [.text(source.id), .text(source.name), .text(source.feedURL.absoluteString), .text(source.siteURL.absoluteString),
             source.logoURL.map { .text($0.absoluteString) } ?? .null, source.logoFilename.map(SQLiteDatabase.Value.text) ?? .null,
             .text(source.accentHex), .double(source.isWordPress ? 1 : 0), .double(source.isEnabled ? 1 : 0),
             .double(source.addedAt.timeIntervalSince1970)])
    }

    /// The logo file belongs to this Mac: storing it is not an edit of the definition.
    public func storeLogoFilename(_ filename: String?, forSource id: String) {
        try? db.execute("UPDATE custom_sources SET logo_filename = ? WHERE id = ?", [filename.map(SQLiteDatabase.Value.text) ?? .null, .text(id)])
    }

    /// Removes the definition. With `removeCachedArticles`, also its unsaved feed cache and
    /// search-index rows (saved stories and reading history always stay).
    public func deleteCustomSource(id: String, removeCachedArticles: Bool) {
        let date = syncDate(.source, id) ?? customSources().first { $0.id == id }?.addedAt
        defer { noteDeletion(.source, id, of: date) }
        try? db.transaction {
            try db.execute("DELETE FROM custom_sources WHERE id = ?", [.text(id)])
            guard removeCachedArticles else { return }
            try db.execute("DELETE FROM articles WHERE source = ? AND id NOT IN (SELECT id FROM saved)", [.text(id)])
            try db.execute("""
                DELETE FROM revisions WHERE id IN (SELECT id FROM catalog WHERE outlet = ?)
                    AND id NOT IN (SELECT id FROM saved) AND id NOT IN (SELECT id FROM history)
                """, [.text(id)])
            try db.execute("""
                DELETE FROM catalog WHERE outlet = ? AND id NOT IN (SELECT id FROM saved) AND id NOT IN (SELECT id FROM history)
                """, [.text(id)])
        }
    }

    /// Articles known for each custom source (feed cache + index), for the settings list.
    public func customSourceArticleCounts() -> [String: Int] {
        let rows = (try? db.query("""
            SELECT outlet, count(*) FROM catalog WHERE outlet >= 'custom:' AND outlet < 'custom;' GROUP BY outlet
            """) { row -> (String, Int)? in
            guard let id = row.text(0) else { return nil }
            return (id, Int(row.double(1)))
        }) ?? []
        return Dictionary(rows, uniquingKeysWith: { a, _ in a })
    }

    /// Canonical feed keys already used by custom sources (duplicate check on add / import).
    public func customFeedKeys() -> Set<String> {
        Set(customSources().map { FeedDiscovery.canonicalKey($0.feedURL) })
    }
}
