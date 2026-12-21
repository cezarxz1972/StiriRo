import Foundation

/// Which articles name which people, institutions and places (`article_entities`, schema v9).
///
/// `article_id` is the row number of the article in `catalog`, so a mention costs a few dozen bytes
/// instead of repeating its URL; a trigger removes the mentions when the article is pruned
/// (saved stories are never pruned). Extraction is incremental: `catalog.entities_v` is NULL for a
/// new or edited row, and `indexEntities` works through those in small batches, newest first.
extension ArticleStore {
    /// Rows read per batch: a few milliseconds of work each time.
    public static let entityBatch = 40

    static func createEntityTables(_ db: SQLiteDatabase) throws {
        try db.transaction {
            if db.integer("SELECT count(*) FROM pragma_table_info('catalog') WHERE name = 'entities_v'") == 0 {
                try db.execute("ALTER TABLE catalog ADD COLUMN entities_v INTEGER")
            }
            try db.execute("""
                CREATE TABLE IF NOT EXISTS article_entities (
                    article_id INTEGER NOT NULL, entity_norm TEXT NOT NULL, entity_display TEXT NOT NULL, entity_type TEXT NOT NULL,
                    PRIMARY KEY (entity_norm, article_id)) WITHOUT ROWID
                """)
            try db.execute("CREATE INDEX IF NOT EXISTS article_entities_article ON article_entities(article_id)")
            try db.execute("CREATE INDEX IF NOT EXISTS catalog_entities_pending ON catalog(published) WHERE entities_v IS NULL")
            try db.execute("""
                CREATE TRIGGER IF NOT EXISTS catalog_entities_ad AFTER DELETE ON catalog BEGIN
                    DELETE FROM article_entities WHERE article_id = old.rowid;
                END
                """)
            // Edited headline or lead, or a body that arrived: read again. A pruned body is not an edit.
            try db.execute("""
                CREATE TRIGGER IF NOT EXISTS catalog_entities_au AFTER UPDATE OF title_norm, summary_norm, body_norm ON catalog
                WHEN new.title_norm != old.title_norm OR new.summary_norm != old.summary_norm
                    OR (new.body_norm != old.body_norm AND new.body_norm != '')
                BEGIN
                    UPDATE catalog SET entities_v = NULL WHERE rowid = new.rowid;
                END
                """)
        }
    }

    // MARK: Indexing

    /// Extracts entities for up to `limit` rows that need it. Returns how many were processed
    /// (0 = nothing left).
    @discardableResult
    public func indexEntities(limit: Int = ArticleStore.entityBatch) -> Int {
        let rows = (try? db.query("""
            SELECT rowid, json, body_text FROM catalog WHERE entities_v IS NULL ORDER BY published DESC LIMIT ?
            """, [.double(Double(limit))]) { row in (row.double(0), row.blob(1), row.text(2)) }) ?? []
        guard !rows.isEmpty else { return 0 }
        try? db.transaction {
            for (rowid, json, body) in rows {
                try db.execute("DELETE FROM article_entities WHERE article_id = ?", [.double(rowid)])
                if let json, let article = try? decoder.decode(Article.self, from: json), !article.isNoise, !article.isPlaceholderTitle {
                    for entity in RomanianEntityExtractor.entities(title: article.title, summary: article.summary, body: body) {
                        try db.execute("""
                            INSERT OR REPLACE INTO article_entities (article_id, entity_norm, entity_display, entity_type) VALUES (?, ?, ?, ?)
                            """, [.double(rowid), .text(entity.norm), .text(entity.display), .text(entity.type.rawValue)])
                    }
                }
                try db.execute("UPDATE catalog SET entities_v = 1 WHERE rowid = ?", [.double(rowid)])
            }
        }
        return rows.count
    }

    /// Articles still waiting for extraction.
    public func pendingEntityCount() -> Int { db.integer("SELECT count(*) FROM catalog WHERE entities_v IS NULL") }

    // MARK: Reading

    private static func entity(_ row: SQLiteDatabase.Row, from column: Int32 = 0) -> NamedEntity? {
        guard let norm = row.text(column), let display = row.text(column + 1),
              let type = row.text(column + 2).flatMap(EntityType.init(rawValue:)) else { return nil }
        return NamedEntity(norm: norm, display: display, type: type)
    }

    /// How many indexed articles name each of these entities.
    public func entityCounts(_ norms: [String]) -> [String: Int] {
        var result: [String: Int] = [:]
        for norm in Set(norms) {
            let count = db.integer("SELECT count(*) FROM article_entities WHERE entity_norm = ?", [.text(norm)])
            if count > 0 { result[norm] = count }
        }
        return result
    }

    /// The entity a search or topic text names: an exact key, or a person's surname ("bolojan"), the most
    /// covered first. nil when fewer than two articles name it.
    public func entity(matching text: String) -> NamedEntity? {
        // The same spelling rules as extraction: "Ministerului Sănătății" finds the ministry.
        let direct = RomanianEntityExtractor.entities(title: text).first
        for norm in [direct?.norm, Self.norm(text)].compactMap({ $0 }) where !norm.isEmpty {
            let exact = try? db.query("""
                SELECT entity_norm, entity_display, entity_type FROM article_entities WHERE entity_norm = ?
                GROUP BY entity_type HAVING count(*) >= 2 ORDER BY count(*) DESC LIMIT 1
                """, [.text(norm)]) { Self.entity($0) }
            if let found = exact?.first { return found }
        }
        let word = Self.norm(text)
        guard word.count >= 4, !word.contains(" ") else { return nil }
        return (try? db.query("""
            SELECT entity_norm, entity_display, entity_type FROM article_entities
            WHERE entity_type = 'person' AND entity_norm LIKE ? GROUP BY entity_norm HAVING count(*) >= 2 ORDER BY count(*) DESC LIMIT 1
            """, [.text("% " + word)]) { Self.entity($0) })?.first
    }

    /// Everything stored about one entity.
    public func dossier(for norm: String, articleLimit: Int = EntityDossier.articleLimit) -> EntityDossier? {
        let forms = (try? db.query("""
            SELECT entity_norm, entity_display, entity_type FROM article_entities WHERE entity_norm = ?
            GROUP BY entity_display, entity_type ORDER BY count(*) DESC LIMIT 1
            """, [.text(norm)]) { Self.entity($0) }) ?? []
        guard let entity = forms.first else { return nil }
        let outlets = (try? db.query("""
            SELECT c.outlet, count(*), min(c.published), max(c.published) FROM article_entities e JOIN catalog c ON c.rowid = e.article_id
            WHERE e.entity_norm = ? GROUP BY c.outlet ORDER BY count(*) DESC, c.outlet
            """, [.text(norm)]) { row -> (NewsSource, Int, Double, Double)? in
                guard let source = row.text(0).flatMap(NewsSource.init(rawValue:)) else { return nil }
                return (source, Int(row.double(1)), row.double(2), row.double(3))
            }) ?? []
        guard !outlets.isEmpty else { return nil }
        let articles = (try? db.query("""
            SELECT c.json FROM article_entities e JOIN catalog c ON c.rowid = e.article_id
            WHERE e.entity_norm = ? ORDER BY c.published DESC, c.id LIMIT ?
            """, [.text(norm), .double(Double(articleLimit))]) { row in
                row.blob(0).flatMap { try? self.decoder.decode(Article.self, from: $0) }
            }) ?? []
        var quotes: [EntityDossier.Quote] = []
        var seen = Set<String>()
        for article in articles where quotes.count < EntityDossier.quoteLimit {
            for quote in EntityDossier.quotes(of: entity, in: article, extracted: extracted(id: article.id)) where seen.insert(quote.quote.id).inserted {
                quotes.append(quote)
            }
        }
        return EntityDossier(entity: entity, totalCount: outlets.reduce(0) { $0 + $1.1 },
                             firstDate: Date(timeIntervalSince1970: outlets.map(\.2).min() ?? 0),
                             lastDate: Date(timeIntervalSince1970: outlets.map(\.3).max() ?? 0),
                             outlets: outlets.map { EntityDossier.Outlet(source: $0.0, count: $0.1) },
                             articles: applyingRevisions(applyingAuthors(articles)), quotes: Array(quotes.prefix(EntityDossier.quoteLimit)))
    }
}
