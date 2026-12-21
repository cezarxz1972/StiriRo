import Foundation

/// „Dosare inteligente" (schema v8, `smart_folders`). Definitions are user data: no cleanup,
/// cap or prune pass ever touches this table. Folders are evaluated entirely inside SQLite
/// (FTS5 MATCH + filters, LIMIT/OFFSET, COUNT), so nothing loads the index into memory and
/// nothing reaches the network.
extension ArticleStore {
    /// Window in which a folder.s unread matches count towards its badge.
    public static let smartFolderUnreadWindow: TimeInterval = 7 * 24 * 3600

    static func createSmartFoldersTable(_ db: SQLiteDatabase) throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS smart_folders (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                icon TEXT NOT NULL,
                query TEXT NOT NULL DEFAULT '',
                author_filter TEXT,
                source_ids TEXT NOT NULL DEFAULT '[]',
                categories TEXT NOT NULL DEFAULT '[]',
                created_at REAL NOT NULL,
                sort_order INTEGER NOT NULL DEFAULT 0)
            """)
    }

    // MARK: CRUD

    /// Every folder in sidebar order.
    public func smartFolders() -> [SmartFolder] {
        let decoder = JSONDecoder()
        return (try? db.query("""
            SELECT id, name, icon, query, author_filter, source_ids, categories, created_at, sort_order
            FROM smart_folders ORDER BY sort_order, created_at, id
            """) { row -> SmartFolder? in
            guard let id = row.text(0), let name = row.text(1) else { return nil }
            let list: (Int32) -> [String] = { column in
                row.text(column).flatMap { try? decoder.decode([String].self, from: Data($0.utf8)) } ?? []
            }
            return SmartFolder(id: id, name: name, icon: row.text(2) ?? SmartFolder.defaultIcon, query: row.text(3) ?? "",
                               authorFilter: row.text(4), sourceIDs: list(5), categories: list(6),
                               createdAt: Date(timeIntervalSince1970: row.double(7)), sortOrder: Int(row.double(8)))
        }) ?? []
    }

    public func smartFolder(id: String) -> SmartFolder? {
        smartFolders().first { $0.id == id }
    }

    /// Inserts or updates one folder (all fields). A new folder without an explicit order goes last.
    public func upsertSmartFolder(_ folder: SmartFolder) {
        putSmartFolder(folder)
        noteChange(.folder, folder.id)
    }

    func putSmartFolder(_ folder: SmartFolder) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let sources = (try? encoder.encode(folder.sourceIDs)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        let categories = (try? encoder.encode(folder.categories)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        try? db.execute("""
            INSERT INTO smart_folders (id, name, icon, query, author_filter, source_ids, categories, created_at, sort_order)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET name = excluded.name, icon = excluded.icon, query = excluded.query,
                author_filter = excluded.author_filter, source_ids = excluded.source_ids,
                categories = excluded.categories, sort_order = excluded.sort_order
            """,
            [.text(folder.id), .text(folder.name), .text(folder.icon), .text(folder.query),
             folder.author.map(SQLiteDatabase.Value.text) ?? .null, .text(sources), .text(categories),
             .double(folder.createdAt.timeIntervalSince1970), .double(Double(folder.sortOrder))])
    }

    /// Next free position at the end of the list.
    public func nextSmartFolderOrder() -> Int {
        db.integer("SELECT coalesce(max(sort_order), -1) + 1 FROM smart_folders")
    }

    public func deleteSmartFolder(id: String) {
        let created = smartFolder(id: id)?.createdAt
        try? db.execute("DELETE FROM smart_folders WHERE id = ?", [.text(id)])
        noteDeletion(.folder, id, of: syncDate(.folder, id) ?? created)
    }

    /// Persists a new sidebar order (ids first to last).
    public func reorderSmartFolders(_ ids: [String]) {
        try? db.transaction {
            for (position, id) in ids.enumerated() {
                try db.execute("UPDATE smart_folders SET sort_order = ? WHERE id = ? AND sort_order <> ?",
                               [.double(Double(position)), .text(id), .double(Double(position))])
                if db.changes() > 0 { noteChange(.folder, id, notify: false) }
            }
        }
        syncObserver?()
    }

    // MARK: Evaluation

    /// WHERE clause and values for `folder` over `catalog c`, or nil when the folder has no filter.
    static func smartFolderFilter(_ folder: SmartFolder) -> (sql: String, values: [SQLiteDatabase.Value])? {
        guard !folder.isEmpty else { return nil }
        var clauses: [String] = []
        var values: [SQLiteDatabase.Value] = []
        if let expression = SmartFolderQuery.ftsExpression(SmartFolderQuery.parse(folder.query)) {
            clauses.append("c.rowid IN (SELECT rowid FROM articles_fts WHERE articles_fts MATCH ?)")
            values.append(.text(expression))
        }
        if let author = folder.author {
            let folded = norm(author)
            if !folded.isEmpty {
                clauses.append("c.author_norm LIKE ?")
                values.append(.text("%\(folded)%"))
            }
        }
        if !folder.sourceIDs.isEmpty {
            clauses.append("c.outlet IN (" + Array(repeating: "?", count: folder.sourceIDs.count).joined(separator: ",") + ")")
            values += folder.sourceIDs.map { .text($0) }
        }
        if !folder.categories.isEmpty {
            // The category lives in the metadata JSON (stored as a BLOB of UTF-8 text).
            clauses.append("json_extract(CAST(c.json AS TEXT), '$.category') IN ("
                           + Array(repeating: "?", count: folder.categories.count).joined(separator: ",") + ")")
            values += folder.categories.map { .text($0) }
        }
        guard !clauses.isEmpty else { return nil }
        return (clauses.joined(separator: " AND "), values)
    }

    /// One page of the folder's articles, newest first, from the whole local index.
    public func smartFolderArticles(_ folder: SmartFolder, limit: Int = 60, offset: Int = 0) -> [Article] {
        guard limit > 0, let filter = Self.smartFolderFilter(folder) else { return [] }
        let decoder = decoder
        let rows = (try? db.query(
            "SELECT c.json FROM catalog c WHERE \(filter.sql) ORDER BY c.published DESC, c.id DESC LIMIT ? OFFSET ?",
            filter.values + [.double(Double(limit)), .double(Double(max(0, offset)))]
        ) { row in row.blob(0).flatMap { try? decoder.decode(Article.self, from: $0) } }) ?? []
        return applyingRevisions(applyingAuthors(rows))
    }

    /// Every matching article, all dates (cheap COUNT, no decoding).
    public func smartFolderCount(_ folder: SmartFolder) -> Int {
        guard let filter = Self.smartFolderFilter(folder) else { return 0 }
        return db.integer("SELECT count(*) FROM catalog c WHERE \(filter.sql)", filter.values)
    }

    /// Matching articles published in the last 7 days that were never read.
    public func smartFolderUnreadCount(_ folder: SmartFolder, now: Date = .now) -> Int {
        guard let filter = Self.smartFolderFilter(folder) else { return 0 }
        let since = now.addingTimeInterval(-Self.smartFolderUnreadWindow).timeIntervalSince1970
        return db.integer("""
            SELECT count(*) FROM catalog c LEFT JOIN reads r ON r.id = c.id
            WHERE \(filter.sql) AND c.published >= ? AND r.id IS NULL
            """, filter.values + [.double(since)])
    }

    /// Badge counts for every folder at once (one pass after a refresh or a read change).
    public func smartFolderUnreadCounts(now: Date = .now) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: smartFolders().map { ($0.id, smartFolderUnreadCount($0, now: now)) })
    }

    /// „Marchează toate ca citite": every unread match of the badge window gets a read marker.
    /// Returns the ids marked, so the app updates its read state without reloading everything.
    @discardableResult
    public func markSmartFolderRead(_ folder: SmartFolder, now: Date = .now) -> [String] {
        guard let filter = Self.smartFolderFilter(folder) else { return [] }
        let since = now.addingTimeInterval(-Self.smartFolderUnreadWindow).timeIntervalSince1970
        let ids = (try? db.query("""
            SELECT c.id FROM catalog c LEFT JOIN reads r ON r.id = c.id
            WHERE \(filter.sql) AND c.published >= ? AND r.id IS NULL
            """, filter.values + [.double(since)]) { $0.text(0) }) ?? []
        guard !ids.isEmpty else { return [] }
        try? db.transaction {
            for id in ids {
                try db.execute("INSERT OR REPLACE INTO reads (id, read) VALUES (?, ?)", [.text(id), .double(now.timeIntervalSince1970)])
                noteChange(.read, id, notify: false)
            }
        }
        syncObserver?()
        trimReads()
        return ids
    }
}
