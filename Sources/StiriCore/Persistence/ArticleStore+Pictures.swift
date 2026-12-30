import Foundation

/// Pictures in the store: the one an article's page leads with wins over what a list showed beside it.
extension ArticleStore {
    /// Every table that keeps whole articles.
    private static let articleTables = ["articles", "catalog", "saved", "history"]

    /// Reader write-back: the page's own picture replaces a different (or missing) one in the feed
    /// cache, the search index, the saved stories and the history, in one transaction.
    /// Returns whether anything changed.
    @discardableResult
    public func recordPageImage(_ url: URL?, for id: String) -> Bool {
        guard let url else { return false }
        var isChanged = false
        try? db.transaction {
            for table in Self.articleTables {
                let rows = try db.query("SELECT json FROM \(table) WHERE id = ?", [.text(id)]) { $0.blob(0) }
                guard let data = rows.first ?? nil, let article = try? decoder.decode(Article.self, from: data) else { continue }
                let updated = article.withPageImage(url)
                guard updated != article, let json = try? encoder.encode(updated) else { continue }
                try db.execute("UPDATE \(table) SET json = ? WHERE id = ?", [.blob(json), .text(id)])
                isChanged = true
            }
        }
        return isChanged
    }

    // MARK: Schema (v15)

    /// Until v15 a HotNews story took the first picture after its link on the homepage, often the next
    /// card's. Those addresses carry the width of the homepage's rendition (`?w=1024`), which neither
    /// the outlet's API nor its pages print. They are replaced by the picture of the page when the
    /// story was opened, and forgotten otherwise: the card then asks the page itself.
    static func dropNeighbourPictures(_ db: SQLiteDatabase) throws {
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        try db.transaction {
            for table in articleTables {
                let rows = try db.query("SELECT id, json FROM \(table) WHERE instr(json, CAST('hotnews.ro' AS BLOB)) AND instr(json, CAST('?w=' AS BLOB))") { row -> (String, Data)? in
                    guard let id = row.text(0), let data = row.blob(1) else { return nil }
                    return (id, data)
                }
                for (id, data) in rows {
                    guard var article = try? decoder.decode(Article.self, from: data), article.source == .hotnews,
                          let picture = article.imageURL, isHomepageRendition(picture) else { continue }
                    article.imageURL = nil
                    let opened = try db.query("SELECT json FROM extracted WHERE id = ?", [.text(id)]) { $0.blob(0) }.first ?? nil
                    let lead = opened.flatMap { try? decoder.decode(ExtractedArticle.self, from: $0) }?.leadImageURL
                    if let lead, !isHomepageRendition(lead) { article = article.withPageImage(lead) }
                    guard let json = try? encoder.encode(article) else { continue }
                    try db.execute("UPDATE \(table) SET json = ? WHERE id = ?", [.blob(json), .text(id)])
                }
            }
        }
    }

    private static func isHomepageRendition(_ url: URL) -> Bool {
        url.host()?.hasSuffix("hotnews.ro") == true && URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "w" } == true
    }
}
