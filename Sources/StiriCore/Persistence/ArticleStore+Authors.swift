import Foundation

/// One byline lookup: what a page (Reader, enrichment, hydration) said about its author.
/// `author == nil` records "inspected, no byline", so the URL is never fetched again for it.
public struct AuthorResult: Sendable, Hashable {
    public var id: String
    public var author: String?
    /// The article, when known: its search-index row is created if it does not exist yet, so
    /// the byline is searchable at once even for a URL the index has never seen.
    public var article: Article?

    public init(id: String, author: String?, article: Article? = nil) {
        self.id = id
        self.author = author
        self.article = article
    }

    public init(article: Article, author: String?) {
        self.init(id: article.id, author: author, article: article)
    }
}

/// Bylines: one row per canonical URL in `authors` (`author` '' = looked, none found;
/// `checked` = when it was inspected), mirrored into the search index (`catalog.author_norm`,
/// and through its triggers `articles_fts`) in the same transaction.
extension ArticleStore {
    // MARK: Schema (v4)

    static func addAuthorCheckedColumn(_ db: SQLiteDatabase) throws {
        let hasColumn = db.integer("SELECT count(*) FROM pragma_table_info('authors') WHERE name = 'checked'") > 0
        guard !hasColumn else { return }
        try db.execute("ALTER TABLE authors ADD COLUMN checked REAL NOT NULL DEFAULT 0")
    }

    // MARK: Reading

    /// Stored bylines for these ids; a value of nil means "already looked, none found".
    public func authorLookup(ids: [String]) -> [String: String?] {
        guard !ids.isEmpty else { return [:] }
        var result: [String: String?] = [:]
        for chunk in Self.chunks(Array(Set(ids))) {
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let rows = (try? db.query("SELECT id, author FROM authors WHERE id IN (\(placeholders))", chunk.map(SQLiteDatabase.Value.text)) { row -> (String, String)? in
                guard let id = row.text(0) else { return nil }
                return (id, row.text(1) ?? "")
            }) ?? []
            for (id, author) in rows { result[id] = author.isEmpty ? String?.none : author }
        }
        return result
    }

    /// Ids among `ids` whose page was already inspected for a byline (found or not).
    public func checkedAuthorIDs(among ids: [String]) -> Set<String> {
        Set(authorLookup(ids: ids).keys)
    }

    /// When this URL was inspected for a byline (nil = never).
    public func authorCheckedAt(id: String) -> Date? {
        (try? db.query("SELECT checked FROM authors WHERE id = ?", [.text(id)]) { Date(timeIntervalSince1970: $0.double(0)) })?.first
    }

    /// Fills `author` from stored bylines where the copy has none (or only a desk byline).
    public func applyingAuthors(_ articles: [Article]) -> [Article] {
        guard !articles.isEmpty else { return articles }
        let lookup = authorLookup(ids: articles.map(\.id))
        guard !lookup.isEmpty else { return articles }
        return articles.map { article in
            guard let found = lookup[article.id], let name = found else { return article }
            return article.withAuthor(name)
        }
    }

    // MARK: Writing

    /// Single byline (kept for callers that only know the URL).
    public func storeAuthor(_ author: String?, for id: String) {
        storeAuthors([AuthorResult(id: id, author: author)])
    }

    /// Reader / extraction write-back: the byline is stored, indexed and searchable at once.
    public func recordAuthor(_ author: String?, for article: Article, now: Date = .now) {
        storeAuthors([AuthorResult(article: article, author: author)], now: now)
    }

    /// Persists a batch of byline results atomically: `authors` (with the time checked) and the
    /// search index (`catalog.author_norm` → `articles_fts`). A named journalist is never
    /// replaced by a desk byline or by "none found". Returns the byline now stored per id.
    @discardableResult
    public func storeAuthors(_ results: [AuthorResult], now: Date = .now) -> [String: String] {
        guard !results.isEmpty else { return [:] }
        let existing = authorLookup(ids: results.map(\.id))
        var stored: [String: String] = [:]
        try? db.transaction {
            for result in results {
                let previous = existing[result.id] ?? nil
                let final = Self.preferredByline(new: result.author, previous: stored[result.id] ?? previous)
                try db.execute("INSERT OR REPLACE INTO authors (id, author, checked) VALUES (?, ?, ?)",
                               [.text(result.id), .text(final ?? ""), .double(now.timeIntervalSince1970)])
                guard let final else { continue }
                stored[result.id] = final
                if let article = result.article, db.integer("SELECT count(*) FROM catalog WHERE id = ?", [.text(result.id)]) == 0 {
                    // A URL the index has never seen gets its row now (an existing row keeps its headline).
                    try Self.upsertMetadata(article.withAuthor(final), db: db, seen: now.timeIntervalSince1970)
                }
                try db.execute("UPDATE catalog SET author_norm = ? WHERE id = ? AND author_norm != ?",
                               [.text(Self.norm(final)), .text(result.id), .text(Self.norm(final))])
            }
        }
        return stored
    }

    /// The byline to keep: a journalist beats a desk, and anything beats none.
    static func preferredByline(new: String?, previous: String?) -> String? {
        let new = AuthorNormalizer.normalize(new)
        guard let previous = AuthorNormalizer.normalize(previous) else { return new }
        guard let new else { return previous }
        if AuthorNormalizer.isDesk(new), !AuthorNormalizer.isDesk(previous) { return previous }
        if AuthorNormalizer.isInitials(new), !AuthorNormalizer.isInitials(previous), !AuthorNormalizer.isDesk(previous) { return previous }
        return new
    }

    // MARK: Consistency

    /// Startup consistency pass (also runs when the store opens): bylines found in cached Reader
    /// extractions are recorded, and every index row whose URL has a known byline gets it in
    /// `author_norm` (a missing or desk value is replaced). Returns the rows fixed.
    @discardableResult
    public func syncAuthorIndex() -> Int {
        Self.syncAuthorIndex(db)
    }

    @discardableResult
    static func syncAuthorIndex(_ db: SQLiteDatabase, now: Date = .now) -> Int {
        let decoder = JSONDecoder()
        var fixed = 0
        try? db.transaction {
            // 1. Reader extractions whose byline never reached `authors` (or only as "none").
            let extracted = try db.query("""
                SELECT e.id, e.json, a.author FROM extracted e LEFT JOIN authors a ON a.id = e.id
                WHERE a.id IS NULL OR a.author = ''
                """) { row -> (String, String?)? in
                guard let id = row.text(0), let data = row.blob(1),
                      let value = try? decoder.decode(ExtractedArticle.self, from: data),
                      let author = AuthorNormalizer.normalize(value.author) else { return nil }
                return (id, author)
            }
            for (id, author) in extracted {
                try db.execute("INSERT OR REPLACE INTO authors (id, author, checked) VALUES (?, ?, ?)",
                               [.text(id), .text(author ?? ""), .double(now.timeIntervalSince1970)])
            }
            // 2. Index rows that lag behind `authors`.
            let rows = try db.query("""
                SELECT a.id, a.author, c.author_norm FROM authors a JOIN catalog c ON c.id = a.id WHERE a.author != ''
                """) { row -> (String, String, String)? in
                guard let id = row.text(0), let author = row.text(1) else { return nil }
                return (id, author, row.text(2) ?? "")
            }
            for (id, author, indexed) in rows {
                let folded = norm(author)
                guard folded != indexed else { continue }
                // Never replace a journalist already indexed with a desk name.
                guard indexed.isEmpty || AuthorNormalizer.isDesk(indexed) || !AuthorNormalizer.isDesk(author) else { continue }
                try db.execute("UPDATE catalog SET author_norm = ? WHERE id = ?", [.text(folded), .text(id)])
                fixed += 1
            }
        }
        return fixed
    }

    static func chunks(_ ids: [String], size: Int = 400) -> [[String]] {
        stride(from: 0, to: ids.count, by: size).map { Array(ids[$0..<min($0 + size, ids.count)]) }
    }
}
