import Foundation

/// Turns whatever was typed as a journalist's name into what outlets need: one identity whatever
/// the diacritics and the order of the names, and the author-page addresses worth trying.
public enum AuthorQueryResolver {
    /// Folded words of the name, initials left out ("Ștefan C. Țăranu" → ["stefan", "taranu"]).
    public static func words(_ name: String) -> [String] { AuthorFilter.significant(name) }

    /// Author-page slugs to try, most likely first: as typed, then surname first ("Popescu Ion" →
    /// "ion-popescu"). A single word is no address (nil route; the outlet's author list may still
    /// name the person, see `slugs(in:matching:)`).
    public static func slugs(_ name: String) -> [String] {
        let words = words(name)
        guard words.count >= 2 else { return [] }
        var orders = [words]
        // Surname typed first: one name moves to the end, or the last one to the front.
        orders.append(Array(words.dropFirst()) + [words[0]])
        orders.append([words[words.count - 1]] + words.dropLast())
        var seen = Set<String>()
        return orders.map { $0.joined(separator: "-") }.filter { seen.insert($0).inserted }
    }

    /// Slugs of an outlet's own author list that belong to the name: all its words, in any order.
    public static func slugs(in known: [String], matching name: String, limit: Int = 3) -> [String] {
        let wanted = words(name)
        guard !wanted.isEmpty else { return [] }
        return Array(known.filter { slug in
            let parts = slug.lowercased().split(separator: "-").map(String.init)
            return wanted.allSatisfy(parts.contains)
        }.prefix(limit))
    }

    /// The byline names this person (one name of several is enough), whatever the order and the
    /// diacritics. A lone surname matches everyone who bears it.
    public static func matches(_ byline: String?, query name: String) -> Bool {
        guard let byline else { return false }
        let wanted = words(name)
        guard !wanted.isEmpty else { return false }
        return AuthorNormalizer.split(byline).contains { person in
            let parts = RomanianText.normalize(person).split(separator: " ").map(String.init)
            return wanted.allSatisfy { word in parts.contains { $0 == word || (word.count >= 3 && $0.hasPrefix(word)) } }
        }
    }

    /// The journalist's name as their author page prints it (`<h1>Sabrina Saghin</h1>`), so every
    /// story of a verified page carries the outlet's own spelling. nil when no heading names them.
    /// Until 2024 Știrile ProTV wrote "Știri scrise de Sabrina Saghin".
    static func heading(authorPage html: String, query name: String) -> String? {
        MarkupScan.matches(of: /<h1\b[^>]*>(.*?)<\/h1>/.dotMatchesNewlines().ignoresCase(), startingWith: "<h1", in: html, limit: 4).lazy
            .compactMap { AuthorNormalizer.normalize(HTMLText.plainText(String($0.output.1)).replacing(/^\s*[^\s]+\s+(?:scrise|semnate|publicate)\s+de\s+/.ignoresCase(), with: "")) }
            .first { !AuthorNormalizer.isDesk($0) && matches($0, query: name) }
    }

    /// The name as typed, capitalised when it was typed in lowercase.
    static func typedName(_ name: String) -> String {
        let typed = HTMLText.collapseWhitespace(name.trimmingCharacters(in: .whitespacesAndNewlines))
        return typed == typed.lowercased() ? typed.capitalized(with: Locale(identifier: "ro_RO")) : typed
    }

    /// Stamps the stories of a verified author page. A byline already naming the journalist stays.
    public static func attribute(_ articles: [Article], to name: String) -> [Article] {
        articles.map { article in
            guard !matches(article.author, query: name) else { return article }
            var copy = article
            copy.author = [name, article.author.flatMap { AuthorNormalizer.isDesk($0) || AuthorNormalizer.isInitials($0) ? nil : $0 }]
                .compactMap { $0 }.joined(separator: ", ")
            return copy
        }
    }
}
