import Foundation

/// „Dosare inteligente": a saved query, journalist or source + topic filter pinned in the
/// sidebar. Evaluated only against the local SQLite index (`catalog` + FTS5 `articles_fts`),
/// whenever the feed refreshes or something is marked read: a folder never polls the network.
public struct SmartFolder: Identifiable, Hashable, Sendable, Codable {
    public var id: String
    public var name: String
    /// SF Symbol shown in the sidebar.
    public var icon: String
    /// Romanian, diacritic-insensitive terms: words (prefix match), `"exact phrases"` and `OR`
    /// (also `SAU`) between alternatives. Empty matches everything the other filters allow.
    public var query: String
    /// Journalist byline filter ("Ion Popescu"), diacritic-insensitive; nil = any author.
    public var authorFilter: String?
    /// Outlet ids (`NewsSource.rawValue`); empty = every outlet.
    public var sourceIDs: [String]
    /// `NewsCategory.rawValue`s; empty = every category.
    public var categories: [String]
    public var createdAt: Date
    public var sortOrder: Int

    public init(id: String = UUID().uuidString, name: String, icon: String = SmartFolder.defaultIcon, query: String,
                authorFilter: String? = nil, sourceIDs: [String] = [], categories: [String] = [],
                createdAt: Date = .now, sortOrder: Int = 0) {
        self.id = id
        self.name = name
        self.icon = icon
        self.query = query
        self.authorFilter = authorFilter
        self.sourceIDs = sourceIDs
        self.categories = categories
        self.createdAt = createdAt
        self.sortOrder = sortOrder
    }

    public static let defaultIcon = "folder.badge.gearshape"
    /// Icons offered in the editor.
    public static let suggestedIcons = [
        "folder.badge.gearshape", "person.text.rectangle", "newspaper", "bolt.badge.clock",
        "building.columns", "chart.line.uptrend.xyaxis", "globe.europe.africa", "cross.case",
        "graduationcap", "sportscourt", "atom", "star", "flag", "magnifyingglass",
    ]

    public var sources: [NewsSource] { sourceIDs.compactMap(NewsSource.init(rawValue:)) }
    public var newsCategories: [NewsCategory] { categories.compactMap(NewsCategory.init(rawValue:)) }

    /// The trimmed author filter, nil when blank.
    public var author: String? {
        guard let name = authorFilter?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name
    }

    /// Nothing to filter on: such a folder would list the whole index, so it cannot be saved.
    public var isEmpty: Bool {
        SmartFolderQuery.parse(query).isEmpty && author == nil && sourceIDs.isEmpty && categories.isEmpty
    }

    /// A name derived from the filters ("Iohannis", "Autor: Ion Popescu", "Digi24").
    public static func suggestedName(query: String, author: String?, sources: [NewsSource]) -> String {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return text.count > 40 ? String(text.prefix(40)) + "…" : text }
        if let author, !author.isEmpty { return "Autor: \(author)" }
        if !sources.isEmpty { return sources.map(\.displayName).joined(separator: ", ") }
        return "Dosar nou"
    }
}

/// Parses a smart folder query into OR-groups of AND-ed terms and phrases, and compiles it to an
/// FTS5 MATCH expression over the folded headline / summary / byline columns.
public enum SmartFolderQuery {
    public enum Item: Hashable, Sendable {
        /// One folded word, prefix-matched ("iohan" finds "Iohannis").
        case term(String)
        /// Folded words that must appear next to each other, in order.
        case phrase([String])
    }

    /// Alternatives (OR) of items that must all match (AND).
    public struct Parsed: Hashable, Sendable {
        public var groups: [[Item]]
        public var isEmpty: Bool { groups.allSatisfy(\.isEmpty) }
    }

    /// Columns a folder searches: stable fields only, so unread counts never jump when a cached
    /// body is pruned.
    public static let columns = ["title_norm", "summary_norm", "author_norm"]

    public static func parse(_ text: String) -> Parsed {
        var groups: [[Item]] = [[]]
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character == "\"" || character == "„" || character == "”" || character == "“" {
                // Quoted phrase up to the next closing quote (or the end).
                var end = text.index(after: index)
                while end < text.endIndex, !"\"”“".contains(text[end]) { end = text.index(after: end) }
                let words = SearchMatcher.terms(String(text[text.index(after: index)..<end]))
                if words.count == 1 { groups[groups.count - 1].append(.term(words[0])) }
                else if !words.isEmpty { groups[groups.count - 1].append(.phrase(words)) }
                index = end < text.endIndex ? text.index(after: end) : end
                continue
            }
            if character.isWhitespace {
                index = text.index(after: index)
                continue
            }
            var end = index
            while end < text.endIndex, !text[end].isWhitespace, !"\"„”“".contains(text[end]) { end = text.index(after: end) }
            let raw = String(text[index..<end])
            if raw == "OR" || raw == "SAU" || raw == "|" {
                if !(groups.last?.isEmpty ?? true) { groups.append([]) }
            } else {
                for word in SearchMatcher.terms(raw) { groups[groups.count - 1].append(.term(word)) }
            }
            index = end
        }
        return Parsed(groups: groups.filter { !$0.isEmpty })
    }

    /// FTS5 expression, or nil when the query has no terms. Every value is a quoted FTS5 string
    /// (already folded to `[a-z0-9 ]`), so user text can never inject FTS5 syntax.
    public static func ftsExpression(_ parsed: Parsed) -> String? {
        guard !parsed.isEmpty else { return nil }
        let groups = parsed.groups.map { items in
            "(" + items.map { item in
                switch item {
                case .term(let word): "\"\(word)\"*"
                case .phrase(let words): "\"\(words.joined(separator: " "))\""
                }
            }.joined(separator: " AND ") + ")"
        }
        let body = groups.count == 1 ? groups[0] : groups.joined(separator: " OR ")
        return "{\(columns.joined(separator: " "))} : (\(body))"
    }

    /// In-memory evaluation with the same semantics (fallback without a database, tests).
    public static func matches(_ article: Article, folder: SmartFolder) -> Bool {
        if !folder.sourceIDs.isEmpty, !folder.sourceIDs.contains(article.source.rawValue) { return false }
        if !folder.categories.isEmpty, !folder.categories.contains(article.category.rawValue) { return false }
        if let author = folder.author {
            let wanted = ArticleStore.norm(author)
            guard ArticleStore.norm(article.author ?? "").contains(wanted) else { return false }
        }
        let parsed = parse(folder.query)
        guard !parsed.isEmpty else { return true }
        let text = ArticleStore.norm([article.title, article.summary, article.author ?? ""].joined(separator: " "))
        let words = text.split(separator: " ").map(String.init)
        return parsed.groups.contains { items in
            items.allSatisfy { item in
                switch item {
                case .term(let word): words.contains { $0.hasPrefix(word) }
                case .phrase(let phrase): (" " + text + " ").contains(" " + phrase.joined(separator: " ") + " ")
                }
            }
        }
    }
}
