import Foundation

/// The parts of Știrile ProTV and the archive days already read (schema v13).
///
/// - `catalog.subsite_id`: which part of stirileprotv.ro a story belongs to (`ProTVEcosystemRegistry`),
///   NULL for other outlets and for addresses no part claims. Derived from the address, so it is
///   filled for every story already indexed.
/// - `archive_days`: past days an outlet answered in full, with how many stories they had. A day is
///   served from the index only while it still holds that many, so a cleanup never makes a day look
///   emptier than it was: it is simply asked for again.
extension ArticleStore {
    /// A complete past day is asked for again after this long.
    static let archiveDayLifetime: TimeInterval = 60 * 24 * 3600

    // MARK: Schema (v13)

    static func addArchiveColumns(_ db: SQLiteDatabase) throws {
        try db.transaction {
            let columns = Set(try db.query("PRAGMA table_info(catalog)") { $0.text(1) })
            if !columns.contains("subsite_id") { try db.execute("ALTER TABLE catalog ADD COLUMN subsite_id TEXT") }
            try db.execute("CREATE INDEX IF NOT EXISTS catalog_subsite ON catalog(subsite_id, published) WHERE subsite_id IS NOT NULL")
            try db.execute("""
                CREATE TABLE IF NOT EXISTS archive_days (
                    day TEXT NOT NULL, outlet TEXT NOT NULL, stories INTEGER NOT NULL, read REAL NOT NULL,
                    PRIMARY KEY (day, outlet)) WITHOUT ROWID
                """)
            let decoder = JSONDecoder(), encoder = JSONEncoder()
            let rows = try db.query("SELECT id, published, json FROM catalog WHERE outlet = ?", [.text(NewsSource.protv.rawValue)]) { row -> (String, Double, Data)? in
                guard let id = row.text(0), let data = row.blob(2) else { return nil }
                return (id, row.double(1), data)
            }
            for (id, published, data) in rows {
                guard let url = URL(string: id) else { continue }
                if let subsite = ProTVEcosystemRegistry.subsite(for: url)?.id {
                    try db.execute("UPDATE catalog SET subsite_id = ? WHERE id = ?", [.text(subsite), .text(id)])
                }
                // Days of 2008–2010 were indexed as if every story had appeared at midnight.
                guard published < ProTVArchiveService.firstExactDay.start.timeIntervalSince1970,
                      let article = try? decoder.decode(Article.self, from: data), let date = article.verifiedDate else { continue }
                let settled = ProTVArchiveService.settled(date, of: article.url)
                guard settled != date else { continue }
                var fixed = article
                fixed.publishedAt = settled?.date ?? date.date
                fixed.datePrecision = settled?.precision ?? .unknown
                guard let json = try? encoder.encode(fixed) else { continue }
                try db.execute("UPDATE catalog SET published = ?, json = ? WHERE id = ?",
                               [.double(fixed.publishedAt.timeIntervalSince1970), .blob(json), .text(id)])
            }
        }
    }

    /// Digi24's pages until 2020 name no reporter, and "Data publicării: 26.05.2014 23:48" stood in
    /// that place: such stories lose the byline "Data publicării", and nothing else.
    static func removeDateBylines(_ db: SQLiteDatabase) throws {
        try db.transaction {
            try db.execute("DELETE FROM authors WHERE author IN ('Data publicării', 'Data actualizării')")
            try db.execute("UPDATE catalog SET author_norm = '' WHERE author_norm IN ('data publicarii', 'data actualizarii')")
            let decoder = JSONDecoder(), encoder = JSONEncoder()
            for table in ["catalog", "articles", "saved", "history"] {
                let rows = try db.query("SELECT id, json FROM \(table) WHERE instr(json, CAST('\"author\":\"Data ' AS BLOB)) > 0") { row -> (String, Data)? in
                    guard let id = row.text(0), let data = row.blob(1) else { return nil }
                    return (id, data)
                }
                for (id, data) in rows {
                    guard var article = try? decoder.decode(Article.self, from: data), AuthorNormalizer.normalize(article.author) == nil else { continue }
                    article.author = nil
                    guard let json = try? encoder.encode(article) else { continue }
                    try db.execute("UPDATE \(table) SET json = ? WHERE id = ?", [.blob(json), .text(id)])
                }
            }
        }
    }

    /// Stories HotNews signs as a desk had the section taken for the reporter ("Burse", "Coronavirus",
    /// "Top News"). They lose that byline, and their page is read again when they are seen.
    static func removeSectionBylines(_ db: SQLiteDatabase) throws {
        let sections = AuthorNormalizer.hotNewsSections.sorted()
        let marks = Array(repeating: "?", count: sections.count).joined(separator: ",")
        let ids = try db.query("SELECT id FROM catalog WHERE outlet = ? AND author_norm IN (\(marks))",
                               [.text(NewsSource.hotnews.rawValue)] + sections.map(SQLiteDatabase.Value.text)) { $0.text(0) }.compactMap { $0 }
        guard !ids.isEmpty else { return }
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        try db.transaction {
            for id in ids {
                try db.execute("DELETE FROM authors WHERE id = ?", [.text(id)])
                try db.execute("UPDATE catalog SET author_norm = '' WHERE id = ?", [.text(id)])
                for table in ["catalog", "articles", "saved", "history"] {
                    guard let data = try db.query("SELECT json FROM \(table) WHERE id = ?", [.text(id)], { $0.blob(0) }).first ?? nil,
                          var article = try? decoder.decode(Article.self, from: data),
                          let author = article.author, AuthorNormalizer.hotNewsSections.contains(RomanianText.normalize(author)) else { continue }
                    article.author = nil
                    guard let json = try? encoder.encode(article) else { continue }
                    try db.execute("UPDATE \(table) SET json = ? WHERE id = ?", [.blob(json), .text(id)])
                }
            }
        }
    }

    /// Kanal D's stories found in its sitemaps carried the day of their last edit (`KanalDDates`).
    /// They stay in the index without a day; times read from pages and feeds are kept.
    static func forgetKanalDDays(_ db: SQLiteDatabase) throws {
        try db.execute("""
            UPDATE catalog SET json = CAST(replace(CAST(json AS TEXT), '"datePrecision":"day"', '"datePrecision":"unknown"') AS BLOB)
            WHERE outlet = ? AND instr(json, CAST('"datePrecision":"day"' AS BLOB)) > 0
            """, [.text(NewsSource.kanald.rawValue)])
    }

    // MARK: Days

    /// Indexed stories of one outlet on one Bucharest calendar day, newest first.
    public func articles(on day: CalendarDay, source: NewsSource) -> [Article] {
        let rows = (try? db.query("SELECT json FROM catalog WHERE outlet = ? AND published >= ? AND published < ? ORDER BY published DESC",
                                  [.text(source.rawValue), .double(day.start.timeIntervalSince1970), .double(day.nextStart.timeIntervalSince1970)]) { row in
            row.blob(0).flatMap { try? self.decoder.decode(Article.self, from: $0) }
        }) ?? []
        return applyingRevisions(applyingAuthors(rows.filter(\.hasVerifiedDate)))
    }

    /// The stories of a past day this Mac already read whole; nil when it has to be asked for.
    public func archivedDay(_ day: CalendarDay, source: NewsSource, now: Date = .now) -> [Article]? {
        guard let known = (try? db.query("SELECT stories, read FROM archive_days WHERE day = ? AND outlet = ?", [.text(day.iso), .text(source.rawValue)]) { row in
            (stories: Int(row.double(0)), read: row.double(1))
        })?.first, now.timeIntervalSince1970 - known.read < Self.archiveDayLifetime else { return nil }
        let articles = articles(on: day, source: source)
        return articles.isEmpty || articles.count < known.stories ? nil : articles
    }

    /// Remembers that an outlet gave everything it has for a day, once its stories are indexed.
    public func recordArchiveDay(_ day: CalendarDay, source: NewsSource, now: Date = .now) {
        let count = articles(on: day, source: source).count
        guard count > 0 else { return }
        try? db.execute("INSERT OR REPLACE INTO archive_days (day, outlet, stories, read) VALUES (?, ?, ?, ?)",
                        [.text(day.iso), .text(source.rawValue), .double(Double(count)), .double(now.timeIntervalSince1970)])
    }

    /// The day an indexed story was given turned out not to be known: it stays findable by its words,
    /// and leaves the day. An exact time read from its page is never touched.
    public func forgetDate(of id: String) {
        guard let article = (try? db.query("SELECT json FROM catalog WHERE id = ?", [.text(id)]) { row in
            row.blob(0).flatMap { try? self.decoder.decode(Article.self, from: $0) }
        })?.first, article.effectiveDatePrecision == .day else { return }
        var undated = article
        undated.datePrecision = .unknown
        guard let json = try? encoder.encode(undated) else { return }
        try? db.execute("UPDATE catalog SET json = ? WHERE id = ?", [.blob(json), .text(id)])
    }

    /// Which of these stories are indexed with a date of their own.
    public func datedIDs(among ids: [String]) -> Set<String> {
        var known = Set<String>()
        for chunk in Self.chunks(ids) {
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let rows = (try? db.query("SELECT id FROM catalog WHERE id IN (\(marks)) AND NOT instr(json, CAST('\"datePrecision\":\"unknown\"' AS BLOB))",
                                      chunk.map(SQLiteDatabase.Value.text)) { $0.text(0) }) ?? []
            known.formUnion(rows)
        }
        return known
    }

    /// How many indexed stories each part of the site has.
    public func subsiteCounts() -> [String: Int] {
        let rows = (try? db.query("SELECT subsite_id, count(*) FROM catalog WHERE subsite_id IS NOT NULL GROUP BY subsite_id") { row in
            row.text(0).map { ($0, Int(row.double(1))) }
        }) ?? []
        return Dictionary(rows, uniquingKeysWith: +)
    }
}
