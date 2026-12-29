import Foundation

/// `author_pages` (schema v14): which journalists have a page of their own on an outlet's site, and
/// at which address ("adriana stere" → `adriana-stere-1-1-1`), so that nobody is looked for there
/// twice. A name the site has no page for is remembered as well, for two weeks.
extension ArticleStore {
    /// What is known about one name.
    public struct AuthorPages: Sendable, Equatable {
        /// Their pages, as the site writes the addresses.
        public var slugs: [String] = []
        /// The site was asked not long ago and has none.
        public var isMissing = false

        public init(slugs: [String] = [], isMissing: Bool = false) {
            self.slugs = slugs
            self.isMissing = isMissing
        }
    }

    /// How long a page is trusted to be there, and a name to have none.
    static let authorPageLife: TimeInterval = 90 * 24 * 3600
    static let authorPageMissingLife: TimeInterval = 14 * 24 * 3600

    static func createAuthorPagesTable(_ db: SQLiteDatabase) throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS author_pages (
                source TEXT NOT NULL, name TEXT NOT NULL, slug TEXT NOT NULL, checked REAL NOT NULL,
                PRIMARY KEY (source, name, slug)) WITHOUT ROWID
            """)
    }

    /// One spelling for a name, whatever the diacritics and the order it was typed in; the numbers a
    /// site adds to an address are not part of it.
    static func authorKey(_ name: String) -> String {
        AuthorQueryResolver.words(name).filter { $0.contains(where: \.isLetter) }.sorted().joined(separator: " ")
    }

    /// The pages of everyone the name may mean: a surname alone finds all who bear it.
    public func authorPages(named name: String, of source: NewsSource, now: Date = .now) -> AuthorPages {
        let oldest = now.addingTimeInterval(-Self.authorPageLife).timeIntervalSince1970, key = Self.authorKey(name)
        guard !key.isEmpty else { return AuthorPages() }
        let known = (try? db.query("SELECT slug FROM author_pages WHERE source = ? AND slug != '' AND checked > ? ORDER BY slug",
                                   [.text(source.rawValue), .double(oldest)]) { $0.text(0) ?? "" }) ?? []
        let slugs = AuthorQueryResolver.slugs(in: known, matching: name)
        guard slugs.isEmpty else { return AuthorPages(slugs: slugs) }
        let asked = db.integer("SELECT count(*) FROM author_pages WHERE source = ? AND name = ? AND slug = '' AND checked > ?",
                               [.text(source.rawValue), .text(key), .double(now.addingTimeInterval(-Self.authorPageMissingLife).timeIntervalSince1970)])
        return AuthorPages(isMissing: asked > 0)
    }

    /// Pages seen on the site, or on its own list of authors.
    public func recordAuthorPages(_ slugs: [String], of source: NewsSource, now: Date = .now) {
        let rows = slugs.map { (slug: $0, key: Self.authorKey($0.replacing("-", with: " "))) }.filter { !$0.key.isEmpty }
        guard !rows.isEmpty else { return }
        try? db.transaction {
            for row in rows {
                try db.execute("INSERT OR REPLACE INTO author_pages (source, name, slug, checked) VALUES (?, ?, ?, ?)",
                               [.text(source.rawValue), .text(row.key), .text(row.slug), .double(now.timeIntervalSince1970)])
                try db.execute("DELETE FROM author_pages WHERE source = ? AND name = ? AND slug = ''", [.text(source.rawValue), .text(row.key)])
            }
        }
    }

    /// The site has no page for this name (every address it could have answered "404").
    public func recordNoAuthorPage(_ name: String, of source: NewsSource, now: Date = .now) {
        let key = Self.authorKey(name)
        guard !key.isEmpty else { return }
        try? db.execute("INSERT OR REPLACE INTO author_pages (source, name, slug, checked) VALUES (?, ?, '', ?)",
                        [.text(source.rawValue), .text(key), .double(now.timeIntervalSince1970)])
    }

    /// A page that is no longer there.
    public func forgetAuthorPage(_ slug: String, of source: NewsSource) {
        try? db.execute("DELETE FROM author_pages WHERE source = ? AND slug = ?", [.text(source.rawValue), .text(slug)])
    }

    func pruneAuthorPages(now: Date) {
        try? db.execute("DELETE FROM author_pages WHERE checked < ? OR (slug = '' AND checked < ?)",
                        [.double(now.addingTimeInterval(-Self.authorPageLife).timeIntervalSince1970),
                         .double(now.addingTimeInterval(-Self.authorPageMissingLife).timeIntervalSince1970)])
    }
}
