import Foundation

/// Publication-date certainty in the store.
///
/// - A listing copy whose date is unknown never overwrites a verified date already stored for the
///   same URL, and the first publication time stays when an outlet re-dates a story (`settlingDates`).
/// - Page facts (hydration, enrichment, Reader) are written back in one transaction: the index row
///   (`catalog` JSON + `published`, and through its triggers `articles_fts`), the feed cache row
///   (`articles`) and the byline (`authors`).
/// - Schema v5 marks index rows whose "date" was really the moment they were found (listings
///   before date certainty existed) as unknown, so they are re-read instead of shown as
///   "chiar acum".
extension ArticleStore {
    // MARK: Schema (v5)

    /// Seconds between `published` and `seen` under which a legacy row's date is taken to be a
    /// fabricated "now" (the listing printed none).
    static let fabricatedDateWindow: Double = 90

    @discardableResult
    static func markFabricatedDates(_ db: SQLiteDatabase) throws -> Int {
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        var fixed = 0
        try db.transaction {
            let rows = try db.query(
                "SELECT id, json FROM catalog WHERE abs(published - seen) < ?", [.double(fabricatedDateWindow)]
            ) { row -> (String, Data)? in
                guard let id = row.text(0), let data = row.blob(1) else { return nil }
                return (id, data)
            }
            for (id, data) in rows {
                // Only legacy rows (no precision recorded) whose URL carries no date of its own.
                guard var article = try? decoder.decode(Article.self, from: data), article.datePrecision == nil,
                      DateArchiveProvider.urlDay(article.url) == nil else { continue }
                article.datePrecision = .unknown
                guard let json = try? encoder.encode(article) else { continue }
                try db.execute("UPDATE catalog SET json = ? WHERE id = ?", [.blob(json), .text(id)])
                fixed += 1
            }
        }
        return fixed
    }

    // MARK: Schema (v8)

    /// Day-only dates whose URL carries no day are read again from the article page (these outlets
    /// always print one there), and texts that kept raw entities are decoded in every table.
    static func repairListingFacts(_ db: SQLiteDatabase) throws {
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        try db.transaction {
            for table in ["catalog", "articles", "saved", "history"] {
                let rows = try db.query("SELECT id, json FROM \(table) WHERE instr(json, CAST('&' AS BLOB)) OR instr(json, CAST('\"day\"' AS BLOB))") { row -> (String, Data)? in
                    guard let id = row.text(0), let data = row.blob(1) else { return nil }
                    return (id, data)
                }
                for (id, data) in rows {
                    guard let article = try? decoder.decode(Article.self, from: data) else { continue }
                    let title = HTMLText.hasEntity(article.title) ? HTMLText.plainText(article.title) : article.title
                    let summary = HTMLText.hasEntity(article.summary) ? HTMLText.plainText(article.summary) : article.summary
                    let isGuess = article.datePrecision == .day && article.source.isBuiltIn && DateArchiveProvider.urlDay(article.url) == nil
                    guard isGuess || title != article.title || summary != article.summary else { continue }
                    var fixed = Article(
                        id: article.id, source: article.source, title: title, summary: summary, url: article.url, imageURL: article.imageURL,
                        publishedAt: article.publishedAt, category: article.category, rawCategory: article.rawCategory, isNoise: article.isNoise,
                        author: article.author, previousTitle: article.previousTitle, previousSummary: article.previousSummary,
                        contentUpdatedAt: article.contentUpdatedAt, datePrecision: isGuess ? .unknown : article.datePrecision,
                        hasVideo: article.hasVideo, videoDuration: article.videoDuration, videoURL: article.videoURL, archivedCopyURL: article.archivedCopyURL)
                    fixed.taggedPerson = article.taggedPerson
                    fixed.hasPageImage = article.hasPageImage
                    guard let json = try? encoder.encode(fixed) else { continue }
                    try db.execute("UPDATE \(table) SET json = ? WHERE id = ?", [.blob(json), .text(id)])
                    if table == "catalog" {
                        try db.execute("UPDATE catalog SET title_norm = ?, summary_norm = ? WHERE id = ?",
                                       [.text(RomanianText.normalize(title)), .text(RomanianText.normalize(summary)), .text(id)])
                    }
                }
            }
        }
    }

    // MARK: Schema (v11)

    /// Digi24's feed gives the time of the last edit (see `EditStampedFeed`), and it was stored as
    /// the publication time. Stories of the last days become unknown again, with the stored time
    /// kept as the edit, so the next refresh or their page gives the real one. Older ones stay:
    /// opening them corrects them.
    static func reopenEditStampedDates(_ db: SQLiteDatabase, now: Date = .now) throws {
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        let cutoff = now.addingTimeInterval(-retention).timeIntervalSince1970
        try db.transaction {
            for (table, outlet) in [("catalog", "outlet"), ("articles", "source")] {
                let rows = try db.query("SELECT json FROM \(table) WHERE \(outlet) = ? AND published >= ?",
                                        [.text(NewsSource.digi24.rawValue), .double(cutoff)]) { $0.blob(0) }
                for data in rows {
                    guard var article = try? decoder.decode(Article.self, from: data), article.effectiveDatePrecision > .day else { continue }
                    article.outletUpdatedAt = article.publishedAt
                    article.datePrecision = .unknown
                    guard let json = try? encoder.encode(article) else { continue }
                    try db.execute("UPDATE \(table) SET json = ? WHERE id = ?", [.blob(json), .text(article.id)])
                }
            }
        }
    }

    // MARK: Reading

    /// What is known about stories found by their address alone, looked up in one go: the real headline,
    /// author, summary, time and picture of the pages read before, so that the list shows them at once
    /// and nothing is read twice. Whatever a story already says itself stays.
    public func enriching(_ articles: [Article]) -> [Article] { applyingAuthors(settlingDates(articles)) }

    /// Copies of articles with the dates already known for their URLs taken into account:
    ///
    /// - an unknown date or a bare day takes the more exact date stored, so finding a story again
    ///   in a listing never un-verifies it;
    /// - when an outlet moves the date of a story forward, the first one stays the publication
    ///   time and the new one is remembered as the edit;
    /// - the latest edit time known is kept;
    /// - a headline made from the address, a missing summary, picture or video never replace the
    ///   ones already read.
    public func settlingDates(_ articles: [Article]) -> [Article] {
        guard !articles.isEmpty else { return articles }
        var stored: [String: Article] = [:]
        for chunk in Self.chunks(Array(Set(articles.map(\.id)))) {
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let rows = (try? db.query("SELECT json FROM catalog WHERE id IN (\(marks))", chunk.map(SQLiteDatabase.Value.text)) { row in
                row.blob(0).flatMap { try? self.decoder.decode(Article.self, from: $0) }
            }) ?? []
            for article in rows { stored[article.id] = article }
        }
        guard !stored.isEmpty else { return articles }
        return articles.map { article in stored[article.id].map { Self.settled(article, known: $0) } ?? article }
    }

    static func settled(_ article: Article, known: Article) -> Article {
        let new = article.effectiveDatePrecision, old = known.effectiveDatePrecision
        var result = article.completed(from: known).withOutletUpdate(known.outletUpdatedAt)
        // The date of a month file is that of its last edit, at best; the page says when it appeared.
        if known.isPlaceholderTitle, !article.isPlaceholderTitle, new > .day { return result }
        if article.isPlaceholderTitle, !known.isPlaceholderTitle, old > .day {
            result.publishedAt = known.publishedAt
            result.datePrecision = known.datePrecision
            return result
        }
        if old > new { return result.withVerifiedDate(known.publishedAt, precision: old) }
        // Under a minute apart it is the same time, printed with and without seconds.
        guard old == new, new > .day, article.publishedAt.timeIntervalSince(known.publishedAt) >= 60 else { return result }
        return result.withOutletUpdate(article.publishedAt).withVerifiedDate(known.publishedAt, precision: old)
    }

    /// The stored copy's date for one URL (tests / diagnostics).
    public func storedDate(id: String) -> (date: Date, precision: DatePrecision)? {
        guard let article = (try? db.query("SELECT json FROM catalog WHERE id = ?", [.text(id)]) { row in
            row.blob(0).flatMap { try? self.decoder.decode(Article.self, from: $0) }
        })?.first else { return nil }
        return (article.publishedAt, article.effectiveDatePrecision)
    }

    // MARK: Writing

    /// Write-back of what article pages said (hydration, background enrichment, Reader): the
    /// verified date, headline, thumbnail and byline reach the search index (`catalog` →
    /// `articles_fts`), the feed cache and `authors` in one transaction. `pageAuthors` records each
    /// page's own byline ("none" included) for the negative cache; omitted ids keep theirs.
    @discardableResult
    public func storeHydrated(_ articles: [Article], pageAuthors: [String: String?] = [:], now: Date = .now) -> [String: String] {
        guard !articles.isEmpty else { return [:] }
        let articles = settlingDates(articles)
        let existing = authorLookup(ids: articles.map(\.id))
        var stored: [String: String] = [:]
        try? db.transaction {
            for article in articles {
                try Self.upsertMetadata(article, db: db, seen: now.timeIntervalSince1970)
                // The offline feed cache keeps its own copy: refresh it when the URL is there.
                if db.integer("SELECT count(*) FROM articles WHERE id = ?", [.text(article.id)]) > 0,
                   let data = try? encoder.encode(article) {
                    try db.execute("UPDATE articles SET published = ?, json = ? WHERE id = ?",
                                   [.double(article.publishedAt.timeIntervalSince1970), .blob(data), .text(article.id)])
                }
                let pageSaid = pageAuthors[article.id]
                guard pageSaid != nil || article.author != nil else { continue }
                let candidate = pageSaid.map { $0 ?? article.author } ?? article.author
                let previous = existing[article.id] ?? nil
                let final = Self.preferredByline(new: candidate, previous: previous)
                try db.execute("INSERT OR REPLACE INTO authors (id, author, checked) VALUES (?, ?, ?)",
                               [.text(article.id), .text(final ?? ""), .double(now.timeIntervalSince1970)])
                guard let final else { continue }
                stored[article.id] = final
                try db.execute("UPDATE catalog SET author_norm = ? WHERE id = ? AND author_norm != ?",
                               [.text(Self.norm(final)), .text(article.id), .text(Self.norm(final))])
            }
        }
        return stored
    }

    /// Reader write-back: the extracted date (and byline) of an opened article, everywhere.
    /// Returns the article as now stored.
    @discardableResult
    public func recordPageFacts(for article: Article, publishedAt: VerifiedDate?, author: String?, now: Date = .now) -> Article {
        var updated = article
        // A page's own date verifies an unknown one; a known date only takes the page's exact
        // time on the same day or an earlier one (an "updated" stamp never moves the article to a
        // later day).
        if let publishedAt, !article.hasVerifiedDate || CalendarDay(containing: publishedAt.date) <= CalendarDay(containing: article.publishedAt) {
            updated = article.withVerifiedDate(publishedAt.date, precision: publishedAt.precision)
        }
        updated = updated.withAuthor(author)
        storeHydrated([updated], pageAuthors: [article.id: AuthorNormalizer.normalize(author)], now: now)
        return updated
    }
}
