import Foundation

/// One local search result: the article, plus a one-line context snippet when the match was
/// found only in the cached body text (not in the title, summary or author).
public struct IndexedSearchHit: Sendable, Hashable {
    public var article: Article
    public var bodySnippet: BodySnippet?

    public struct BodySnippet: Sendable, Hashable {
        public var text: String
        /// Range of the matched word inside `text`, for highlighting.
        public var highlight: Range<String.Index>
    }
}

/// Size and contents of the search index (Settings › Stocare).
public struct IndexStats: Sendable, Equatable {
    public var articleCount = 0
    public var bodyCount = 0
    public var perSource: [NewsSource: Int] = [:]
    /// Pages in use (what the cap measures).
    public var usedBytes = 0
    /// Database + WAL + shared-memory files on disk.
    public var fileBytes = 0

    public init() {}
}

/// What one storage-cap pass removed.
public struct CapReport: Sendable, Equatable {
    public var bodiesStripped = 0
    public var rowsDeleted = 0
    public var bytesBefore = 0
    public var bytesAfter = 0

    public init() {}
}

/// Compact full-text search index.
///
/// `catalog` holds one lightweight row per canonical URL (metadata JSON plus diacritic-folded,
/// lowercase search columns, and optionally the article's plain-text body). `articles_fts` is an
/// FTS5 external-content index over those columns, kept in sync by triggers, so the text is
/// stored once. Raw HTML and images are never stored here.
///
/// Recall: FTS5 prefix queries (`"term"*`) answer instantly; a second pass finds the indexed words
/// that contain the term anywhere (`articles_vocab`, the index's own word list) and matches those,
/// so partial words and short letter sequences never return zero results. No query reads the
/// article table row by row, and all of them run in SQLite with LIMIT/OFFSET: nothing ever loads
/// the whole index into memory.
extension ArticleStore {
    /// Default byte cap for the database (Settings can change it via `StorageBudget`).
    public static let defaultDatabaseCap = 35 * 1024 * 1024
    /// Unsaved plain-text bodies: kept 7 days, at most 150 articles.
    public static let bodyRetention: TimeInterval = 7 * 24 * 3600
    public static let unsavedBodyLimit = 150
    /// Longest body kept per article (characters).
    static let bodyCharacterLimit = 30_000
    /// Columns searched in "Toate" mode, in FTS5 column order.
    static let searchColumns = ["title_norm", "summary_norm", "author_norm", "body_norm", "source", "url_slug"]

    // MARK: Schema

    static func migrateToSearchIndex(_ db: SQLiteDatabase) throws {
        try db.transaction {
            try db.execute("""
                CREATE TABLE IF NOT EXISTS catalog (
                    rowid INTEGER PRIMARY KEY,
                    id TEXT NOT NULL UNIQUE,
                    outlet TEXT NOT NULL,
                    published REAL NOT NULL,
                    seen REAL NOT NULL,
                    json BLOB NOT NULL,
                    title_norm TEXT NOT NULL,
                    summary_norm TEXT NOT NULL,
                    author_norm TEXT NOT NULL,
                    body_norm TEXT NOT NULL DEFAULT '',
                    source TEXT NOT NULL,
                    url_slug TEXT NOT NULL,
                    body_text TEXT,
                    body_at REAL,
                    has_video INTEGER,
                    video_duration REAL,
                    subsite_id TEXT)
                """)
            try db.execute("CREATE INDEX IF NOT EXISTS catalog_published ON catalog(published)")
            try db.execute("CREATE INDEX IF NOT EXISTS catalog_body_at ON catalog(body_at) WHERE body_at IS NOT NULL")
            try db.execute("""
                CREATE VIRTUAL TABLE IF NOT EXISTS articles_fts USING fts5(
                    title_norm, summary_norm, author_norm, body_norm, source, url_slug,
                    content='catalog', content_rowid='rowid', tokenize='unicode61 remove_diacritics 2')
                """)
            let columns = searchColumns.joined(separator: ", ")
            let newValues = searchColumns.map { "new.\($0)" }.joined(separator: ", ")
            let oldValues = searchColumns.map { "old.\($0)" }.joined(separator: ", ")
            try db.execute("""
                CREATE TRIGGER IF NOT EXISTS catalog_ai AFTER INSERT ON catalog BEGIN
                    INSERT INTO articles_fts(rowid, \(columns)) VALUES (new.rowid, \(newValues));
                END
                """)
            try db.execute("""
                CREATE TRIGGER IF NOT EXISTS catalog_ad AFTER DELETE ON catalog BEGIN
                    INSERT INTO articles_fts(articles_fts, rowid, \(columns)) VALUES ('delete', old.rowid, \(oldValues));
                END
                """)
            try db.execute("""
                CREATE TRIGGER IF NOT EXISTS catalog_au AFTER UPDATE OF \(columns) ON catalog BEGIN
                    INSERT INTO articles_fts(articles_fts, rowid, \(columns)) VALUES ('delete', old.rowid, \(oldValues));
                    INSERT INTO articles_fts(rowid, \(columns)) VALUES (new.rowid, \(newValues));
                END
                """)

            // Backfill from every table that holds articles; the newest copy wins.
            let decoder = JSONDecoder()
            let hasArchive = db.integer("SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = 'archive'") > 0
            var sources = ["history", "saved", "articles"]
            if hasArchive { sources.insert("archive", at: 0) }
            let now = Date.now.timeIntervalSince1970
            for table in sources {
                let rows = try db.query("SELECT json FROM \(table)") { row in
                    row.blob(0).flatMap { try? decoder.decode(Article.self, from: $0) }
                }
                for article in rows {
                    try upsertMetadata(article, db: db, seen: now)
                }
            }
            // Bodies already extracted (7-day cache, saved stories).
            let extracted = try db.query("SELECT id, json, date FROM extracted") { row -> (String, ExtractedArticle, Double)? in
                guard let id = row.text(0), let data = row.blob(1),
                      let value = try? decoder.decode(ExtractedArticle.self, from: data) else { return nil }
                return (id, value, row.double(2))
            }
            for (id, value, date) in extracted {
                let text = plainText(of: value)
                guard !text.isEmpty else { continue }
                try db.execute(
                    "UPDATE catalog SET body_text = ?, body_norm = ?, body_at = ? WHERE id = ?",
                    [.text(text), .text(norm(text)), .double(date), .text(id)]
                )
            }
            if hasArchive { try db.execute("DROP TABLE archive") }
        }
    }

    // MARK: Schema (v7)

    static func addQueryIndexes(_ db: SQLiteDatabase) throws {
        try db.transaction {
            for (name, columns) in [
                ("catalog_outlet", "catalog(outlet, published)"), ("articles_source", "articles(source)"),
                ("saved_date", "saved(date)"), ("history_date", "history(date)"), ("extracted_date", "extracted(date)"),
                ("authors_checked", "authors(checked)"), ("sent_alerts_sent", "sent_alerts(sent)"),
            ] {
                try db.execute("CREATE INDEX IF NOT EXISTS \(name) ON \(columns)")
            }
            try db.execute("CREATE VIRTUAL TABLE IF NOT EXISTS articles_vocab USING fts5vocab('articles_fts', 'row')")
        }
    }

    // MARK: Schema (v12)

    /// `has_video` (NULL = its page was not read yet, 0, 1) and `video_duration` in seconds. Filled
    /// at once for stories whose address says so and for those already opened in the Reader.
    static func addVideoColumns(_ db: SQLiteDatabase) throws {
        try db.transaction {
            let columns = Set(try db.query("PRAGMA table_info(catalog)") { $0.text(1) })
            if !columns.contains("has_video") { try db.execute("ALTER TABLE catalog ADD COLUMN has_video INTEGER") }
            if !columns.contains("video_duration") { try db.execute("ALTER TABLE catalog ADD COLUMN video_duration REAL") }
            try db.execute("CREATE INDEX IF NOT EXISTS catalog_video ON catalog(published) WHERE has_video = 1")
            try db.execute("""
                UPDATE catalog SET has_video = 1 WHERE has_video IS NULL
                    AND (id LIKE '%/video/%' OR url_slug LIKE 'video %' OR url_slug LIKE '% video')
                """)
            let decoder = JSONDecoder()
            let opened = try db.query("SELECT id, json FROM extracted") { row -> (String, Bool)? in
                guard let id = row.text(0), let data = row.blob(1),
                      let value = try? decoder.decode(ExtractedArticle.self, from: data) else { return nil }
                return (id, value.video != nil)
            }
            for (id, hasVideo) in opened where hasVideo {
                try db.execute("UPDATE catalog SET has_video = 1 WHERE id = ?", [.text(id)])
            }
        }
    }

    // MARK: Integrity

    /// `PRAGMA quick_check`: true when the file is structurally sound (no index cross-check, so
    /// it stays fast on a full database).
    public func isHealthy() -> Bool {
        ((try? db.query("PRAGMA quick_check(1)") { $0.text(0) }) ?? []) == ["ok"]
    }

    /// Whether the full-text index agrees with the article table.
    public func isSearchIndexConsistent() -> Bool {
        (try? db.execute("INSERT INTO articles_fts(articles_fts, rank) VALUES ('integrity-check', 1)")) != nil
    }

    // MARK: Folding

    /// Folded, lowercase text with single spaces ("Ședința de Guvern" → "sedinta de guvern").
    static func norm(_ text: String) -> String {
        RomanianText.normalize(text).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    /// Searchable words of the URL slug (".../guvernul-aproba-bugetul-4076039" → "guvernul aproba bugetul 4076039").
    static func urlSlug(_ url: URL) -> String {
        let last = url.pathComponents.last(where: { $0 != "/" && !$0.isEmpty }) ?? ""
        let stem = last.split(separator: ".").first.map(String.init) ?? last
        return norm(stem)
    }

    /// Plain text of an extracted article: every text block and caption, one per line.
    static func plainText(of extracted: ExtractedArticle) -> String {
        let text = extracted.blocks.compactMap(ArticleTextFinder.text(of:)).joined(separator: "\n")
        return text.count > bodyCharacterLimit ? String(text.prefix(bodyCharacterLimit)) : text
    }

    /// Whatever writes a row comes through here: a headline made from an address never replaces what
    /// the outlet's page or lists already gave for it.
    static func upsertMetadata(_ given: Article, db: SQLiteDatabase, seen: Double) throws {
        var article = given
        if given.isPlaceholderTitle, let known = try storedCopy(of: given.id, db: db), !known.isPlaceholderTitle { article = settled(given, known: known) }
        // Metadata only: thumbnails stay as URLs, and the bulky revision fields are not indexed.
        var light = article
        light.previousTitle = nil
        light.previousSummary = nil
        light.contentUpdatedAt = nil
        light.bodyUpdatedAt = nil
        guard let data = try? JSONEncoder().encode(light) else { return }
        try db.execute(
            """
            INSERT INTO catalog (id, outlet, published, seen, json, title_norm, summary_norm, author_norm, source, url_slug,
                has_video, video_duration, subsite_id)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                outlet = excluded.outlet, published = excluded.published, seen = max(seen, excluded.seen),
                json = excluded.json, title_norm = excluded.title_norm, summary_norm = excluded.summary_norm,
                author_norm = CASE WHEN excluded.author_norm = '' THEN author_norm ELSE excluded.author_norm END,
                source = excluded.source, url_slug = excluded.url_slug,
                has_video = coalesce(excluded.has_video, has_video), video_duration = coalesce(excluded.video_duration, video_duration),
                subsite_id = excluded.subsite_id
            """,
            [.text(article.id), .text(article.source.rawValue), .double(article.publishedAt.timeIntervalSince1970),
             .double(seen), .blob(data), .text(norm(article.title)), .text(norm(article.summary)),
             .text(norm(article.author ?? "")), .text(norm(article.source.displayName)), .text(urlSlug(article.url)),
             (article.hasVideo ?? (article.hasVideoHint ? true : nil)).map { .double($0 ? 1 : 0) } ?? .null,
             article.videoDuration.map { .double($0) } ?? .null, article.subsite.map { .text($0.id) } ?? .null]
        )
    }

    private static func storedCopy(of id: String, db: SQLiteDatabase) throws -> Article? {
        try db.query("SELECT json FROM catalog WHERE id = ?", [.text(id)]) { row in
            row.blob(0).flatMap { try? JSONDecoder().decode(Article.self, from: $0) }
        }.first
    }

    // MARK: Indexing

    /// Upserts lightweight metadata (title, summary, author, date, URL, source) for each article.
    public func indexMetadata(_ articles: [Article], now: Date = .now) {
        guard !articles.isEmpty else { return }
        // Bylines already found for these URLs are indexed too (a feed copy carries none, or only
        // the desk), so `author_norm` never goes stale when a row is first inserted or refreshed.
        // A dateless listing copy never replaces a verified date already known for the URL.
        let articles = settlingDates(applyingAuthors(articles))
        let seen = now.timeIntervalSince1970
        try? db.transaction {
            for article in articles {
                try Self.upsertMetadata(article, db: db, seen: seen)
            }
        }
    }

    /// Stores the article's plain-text body (never HTML) so it is searchable; unsaved bodies are a
    /// rolling cache (see `pruneBodies`), saved ones stay.
    public func indexBody(_ extracted: ExtractedArticle, for article: Article, now: Date = .now) {
        let text = Self.plainText(of: extracted)
        guard !text.isEmpty else { return }
        try? db.transaction {
            try Self.upsertMetadata(article, db: db, seen: now.timeIntervalSince1970)
            try db.execute(
                "UPDATE catalog SET body_text = ?, body_norm = ?, body_at = ? WHERE id = ?",
                [.text(text), .text(Self.norm(text)), .double(now.timeIntervalSince1970), .text(article.id)]
            )
        }
    }

    /// Whether the index holds a body for this URL (tests / diagnostics).
    public func hasIndexedBody(id: String) -> Bool {
        db.integer("SELECT count(*) FROM catalog WHERE id = ? AND body_at IS NOT NULL", [.text(id)]) > 0
    }

    public func isIndexed(id: String) -> Bool {
        db.integer("SELECT count(*) FROM catalog WHERE id = ?", [.text(id)]) > 0
    }

    // MARK: Search

    /// Words tried for one mid-word term; only one or two letters ever match more.
    static let vocabularyLimit = 400

    /// `"term"*` or any indexed word that contains `term`.
    private func anywhereExpression(_ term: String) -> String {
        let words = (try? db.query("SELECT term FROM articles_vocab WHERE term LIKE ? LIMIT \(Self.vocabularyLimit)",
                                   [.text("%_\(term)%")]) { $0.text(0) }) ?? []
        let inside = words.map { "\"\($0)\"" }
        return "(" + (["\"\(term)\"*"] + inside).joined(separator: " OR ") + ")"
    }

    /// Paged local search over the index: FTS5 prefix matches first (ranked: headline phrase,
    /// author, bm25 with headline weight, then newest), then mid-word substring matches.
    /// Every query word must appear in some searched column (AND).
    public func searchIndex(_ query: SearchQuery, limit: Int = 200, offset: Int = 0) -> [IndexedSearchHit] {
        let terms = SearchMatcher.terms(query.text)
        guard limit > 0 else { return [] }
        guard !terms.isEmpty else { return query.isBrowsing ? browseIndex(query, limit: limit, offset: offset) : [] }
        let columns: [String]
        switch query.mode {
        case .all: columns = Self.searchColumns
        case .title: columns = ["title_norm"]
        case .author: columns = ["author_norm"]
        }
        let scope = query.mode == .all ? "" : "{\(columns[0])} : "
        let prefixQuery = scope + "(" + terms.map { "\"\($0)\"*" }.joined(separator: " ") + ")"
        // Second pass: the same words, also where they sit inside a longer indexed word.
        let anywhereQuery = scope + "(" + terms.map(anywhereExpression).joined(separator: " AND ") + ")"
        var values: [SQLiteDatabase.Value] = [.text(prefixQuery), .text(anywhereQuery)]

        let (filter, filterValues) = Self.filterClause(query)
        values += filterValues

        let phrase = terms.joined(separator: " ")
        let order: String
        switch query.sort {
        case .newest: order = "c.published DESC, c.id DESC"
        case .oldest: order = "c.published ASC, c.id ASC"
        case .relevance:
            order = "h.tier ASC, (c.title_norm LIKE ?) DESC, (c.author_norm LIKE ?) DESC, h.rank ASC, c.published DESC"
            values += [.text("%\(phrase)%"), .text("%\(phrase)%")]
        }
        values += [.double(Double(limit)), .double(Double(max(0, offset)))]

        let sql = """
            WITH fts AS (
                SELECT rowid AS r, bm25(articles_fts, 10.0, 3.0, 6.0, 1.0, 0.5, 2.0) AS rank
                FROM articles_fts WHERE articles_fts MATCH ?
            ),
            hits AS (
                SELECT r, 0 AS tier, rank FROM fts
                UNION ALL
                SELECT rowid AS r, 1 AS tier, 0.0 AS rank FROM articles_fts
                WHERE articles_fts MATCH ? AND rowid NOT IN (SELECT r FROM fts)
            )
            SELECT c.json, c.title_norm || ' ' || c.summary_norm || ' ' || c.author_norm, c.body_text, c.has_video, c.video_duration
            FROM hits h JOIN catalog c ON c.rowid = h.r
            \(filter)
            ORDER BY \(order)
            LIMIT ? OFFSET ?
            """
        let decoder = decoder
        let rows = (try? db.query(sql, values) { row -> (Article, String, String?)? in
            guard let data = row.blob(0), var article = try? decoder.decode(Article.self, from: data) else { return nil }
            if article.hasVideo == nil, !row.isNull(3) { article.hasVideo = row.double(3) == 1 }
            if article.videoDuration == nil, !row.isNull(4) { article.videoDuration = row.double(4) }
            return (article, row.text(1) ?? "", row.text(2))
        }) ?? []

        let articles = applyingRevisions(applyingAuthors(rows.map(\.0)))
        return zip(articles, rows).map { article, row in
            var hit = IndexedSearchHit(article: article)
            // Badge body-only matches with a context line from the original (diacritic) text.
            if query.mode == .all, let body = row.2,
               let missing = terms.first(where: { !row.1.contains($0) }),
               let snippet = ArticleTextFinder.snippet(for: missing, in: body) {
                hit.bodySnippet = IndexedSearchHit.BodySnippet(text: snippet.text, highlight: snippet.match)
            }
            return hit
        }
    }

    /// Everything of a period or of a part of the site, when no word was typed.
    private func browseIndex(_ query: SearchQuery, limit: Int, offset: Int) -> [IndexedSearchHit] {
        let (filter, values) = Self.filterClause(query)
        let direction = query.sort == .oldest ? "ASC" : "DESC"
        let rows = (try? db.query("SELECT c.json FROM catalog c \(filter) ORDER BY c.published \(direction), c.id \(direction) LIMIT ? OFFSET ?",
                                  values + [.double(Double(limit)), .double(Double(max(0, offset)))]) { row in
            row.blob(0).flatMap { try? self.decoder.decode(Article.self, from: $0) }
        }) ?? []
        return applyingRevisions(applyingAuthors(rows)).map { IndexedSearchHit(article: $0) }
    }

    /// Outlet, part of the Știrile ProTV site, period and "Doar video" as SQL over `catalog c`. A story whose date is not known is
    /// in no period ("unknown" is part of its JSON).
    private static func filterClause(_ query: SearchQuery) -> (sql: String, values: [SQLiteDatabase.Value]) {
        var conditions: [String] = [], values: [SQLiteDatabase.Value] = []
        if !query.sources.isEmpty {
            let sources = query.sources.map(\.rawValue).sorted()
            conditions.append("c.outlet IN (" + Array(repeating: "?", count: sources.count).joined(separator: ",") + ")")
            values += sources.map { .text($0) }
        }
        if let start = query.period.start {
            conditions.append("c.published >= ?")
            values.append(.double(start.timeIntervalSince1970))
        }
        if let end = query.period.end {
            conditions.append("c.published < ?")
            values.append(.double(end.timeIntervalSince1970))
        }
        if query.period != .allTime {
            conditions.append("NOT instr(c.json, CAST('\"datePrecision\":\"unknown\"' AS BLOB))")
        }
        if query.videoOnly { conditions.append("c.has_video = 1") }
        // Parts of the Știrile ProTV site say nothing about the other outlets.
        let parts = ProTVEcosystemRegistry.including(query.subsites).sorted()
        if !parts.isEmpty {
            conditions.append("(c.outlet <> ? OR c.subsite_id IN (" + Array(repeating: "?", count: parts.count).joined(separator: ",") + "))")
            values += [.text(NewsSource.protv.rawValue)] + parts.map { .text($0) }
        }
        return (conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND "), values)
    }

    /// How many indexed articles match, per outlet (cheap: no JSON decoding).
    public func countIndex(_ query: SearchQuery) -> [NewsSource: Int] {
        let terms = SearchMatcher.terms(query.text)
        guard !terms.isEmpty else { return [:] }
        let scope = switch query.mode {
        case .all: ""
        case .title: "{title_norm} : "
        case .author: "{author_norm} : "
        }
        let match = scope + "(" + terms.map(anywhereExpression).joined(separator: " AND ") + ")"
        let rows = (try? db.query("""
            SELECT c.outlet, count(*) FROM articles_fts f JOIN catalog c ON c.rowid = f.rowid
            WHERE articles_fts MATCH ? GROUP BY c.outlet
            """, [.text(match)]) { row -> (NewsSource, Int)? in
            guard let source = row.text(0).flatMap(NewsSource.init(rawValue:)) else { return nil }
            return (source, Int(row.double(1)))
        }) ?? []
        return Dictionary(rows, uniquingKeysWith: +)
    }

    // MARK: Size and pruning

    public func indexStats() -> IndexStats {
        var stats = IndexStats()
        stats.articleCount = db.integer("SELECT count(*) FROM catalog")
        stats.bodyCount = db.integer("SELECT count(*) FROM catalog WHERE body_at IS NOT NULL")
        let rows = (try? db.query("SELECT outlet, count(*) FROM catalog GROUP BY outlet") { row -> (NewsSource, Int)? in
            guard let source = row.text(0).flatMap(NewsSource.init(rawValue:)) else { return nil }
            return (source, Int(row.double(1)))
        }) ?? []
        stats.perSource = Dictionary(rows, uniquingKeysWith: +)
        stats.usedBytes = usedBytes()
        stats.fileBytes = fileBytes()
        return stats
    }

    /// Bytes in pages that hold data (page_count − freelist), which shrinks right after deletes.
    public func usedBytes() -> Int {
        let pageSize = db.integer("PRAGMA page_size")
        return max(0, db.integer("PRAGMA page_count") - db.integer("PRAGMA freelist_count")) * pageSize
    }

    /// Database, WAL and shared-memory files as they are on disk.
    public func fileBytes() -> Int {
        let path = fileURL.path(percentEncoded: false)
        return [path, path + "-wal", path + "-shm"].reduce(0) { total, file in
            total + ((try? FileManager.default.attributesOfItem(atPath: file)[.size] as? Int) ?? 0)
        }
    }

    public func walBytes() -> Int {
        let path = fileURL.path(percentEncoded: false) + "-wal"
        return (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
    }

    /// Strips plain-text bodies of unsaved articles older than `bodyRetention`, and beyond the
    /// newest `unsavedBodyLimit`; the metadata row stays searchable. Returns bodies stripped.
    @discardableResult
    public func pruneBodies(now: Date = .now) -> Int {
        let cutoff = now.addingTimeInterval(-Self.bodyRetention).timeIntervalSince1970
        var stripped = 0
        try? db.execute("""
            UPDATE catalog SET body_text = NULL, body_norm = '', body_at = NULL
            WHERE body_at IS NOT NULL AND body_at < ? AND id NOT IN (SELECT id FROM saved)
            """, [.double(cutoff)])
        stripped += db.changes()
        try? db.execute("""
            UPDATE catalog SET body_text = NULL, body_norm = '', body_at = NULL
            WHERE rowid IN (SELECT rowid FROM catalog WHERE body_at IS NOT NULL AND id NOT IN (SELECT id FROM saved)
                            ORDER BY body_at DESC LIMIT -1 OFFSET \(Self.unsavedBodyLimit))
            """)
        stripped += db.changes()
        // The rich extracted cache follows the same bound (saved stories keep theirs).
        try? db.execute("""
            DELETE FROM extracted WHERE id IN (SELECT id FROM extracted ORDER BY date DESC LIMIT -1 OFFSET \(Self.unsavedBodyLimit))
                AND id NOT IN (SELECT id FROM saved)
            """)
        return stripped
    }

    /// Keeps the database under `maxBytes`: first the oldest unsaved bodies, then the unsaved
    /// metadata rows found longest ago (not the oldest stories: those are what an archive search
    /// just brought) that are not in the 7-day feed cache, in small batches; then folds
    /// the WAL back and returns free pages to the file system. Saved stories, history, alert
    /// rules and settings are never touched.
    @discardableResult
    public func enforceStorageCap(maxBytes: Int, now: Date = .now) -> CapReport {
        var report = CapReport()
        report.bytesBefore = usedBytes()
        let recent = now.addingTimeInterval(-Self.retention).timeIntervalSince1970
        var rounds = 0
        while usedBytes() > maxBytes, rounds < 400 {
            rounds += 1
            // Unsaved body revision snapshots are the most expendable text.
            let snapshots = stripOldestBodyRevisions()
            report.bodiesStripped += snapshots
            if snapshots > 0 { continue }
            try? db.execute("""
                UPDATE catalog SET body_text = NULL, body_norm = '', body_at = NULL
                WHERE rowid IN (SELECT rowid FROM catalog WHERE body_at IS NOT NULL AND id NOT IN (SELECT id FROM saved)
                                ORDER BY body_at ASC LIMIT 25)
                """)
            let stripped = db.changes()
            report.bodiesStripped += stripped
            if stripped > 0 { continue }
            try? db.execute("""
                DELETE FROM catalog WHERE rowid IN (
                    SELECT rowid FROM catalog
                    WHERE published < ? AND id NOT IN (SELECT id FROM saved) AND id NOT IN (SELECT id FROM articles)
                        AND id NOT IN (SELECT id FROM history)
                    ORDER BY seen ASC, published ASC LIMIT 250)
                """, [.double(recent)])
            let deleted = db.changes()
            report.rowsDeleted += deleted
            if deleted == 0 { break }
            if rounds % 8 == 0 { try? db.execute("INSERT INTO articles_fts(articles_fts) VALUES ('optimize')") }
        }
        if report.rowsDeleted > 0 || report.bodiesStripped > 0 {
            try? db.execute("INSERT INTO articles_fts(articles_fts) VALUES ('optimize')")
        }
        compact()
        report.bytesAfter = usedBytes()
        return report
    }

    /// Folds the WAL into the database, truncates it, and hands free pages back to the disk.
    public func compact() {
        try? db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        try? db.execute("PRAGMA incremental_vacuum")
        try? db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    public func autoVacuumMode() -> Int { db.integer("PRAGMA auto_vacuum") }

    // MARK: Meta values

    public func metaDate(_ key: String) -> Date? {
        guard let data = (try? db.query("SELECT value FROM meta WHERE key = ?", [.text(key)]) { $0.blob(0) })?.first,
              let seconds = Double(String(decoding: data, as: UTF8.self)) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    public func setMetaDate(_ date: Date, for key: String) {
        try? db.execute("INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)",
                        [.text(key), .blob(Data(String(date.timeIntervalSince1970).utf8))])
    }
}
