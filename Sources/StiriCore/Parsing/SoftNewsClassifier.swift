import Foundation

/// Strict "hard news" mode: on top of `NoiseFilter` (advertorials, horoscopes, promo) it flags
/// zodiac, celebrity/tabloid, lifestyle and soft clickbait pieces.
public enum SoftNewsClassifier {
    public static func isSoft(_ article: Article) -> Bool {
        if article.isNoise { return true }
        if NoiseFilter.isNoise(title: article.title, rawCategory: article.rawCategory, url: article.url) { return true }

        let category = " " + fold(article.rawCategory ?? "") + " "
        if softCategories.contains(where: { category.contains(" " + $0) }) { return true }

        let path = article.url.path().lowercased()
        if softPathSegments.contains(where: path.contains) { return true }

        let title = " " + fold(article.title) + " "
        if foldedTitleWords.contains(where: { title.contains(" " + $0) }) { return true }
        if foldedClickbait.contains(where: { title.contains(" " + $0 + " ") }) { return true }
        return false
    }

    /// Folded words separated by single spaces ("S-a afișat" → "s a afisat").
    static func fold(_ text: String) -> String {
        RomanianText.normalize(text).split(separator: " ").joined(separator: " ")
    }

    private static let foldedTitleWords = softTitleWords.map(fold)
    private static let foldedClickbait = clickbaitPhrases.map(fold)

    /// Outlet taxonomy word prefixes for entertainment, celebrity and lifestyle sections (folded).
    static let softCategories = [
        "monden", "showbiz", "vedete", "lifestyle", "life", "horoscop", "zodiac", "entertainment",
        "divertisment", "cancan", "bfashion", "fashion", "moda ", "frumusete", "retete", "culinar", "inedit",
        "astrolog", "tarot",
    ]

    /// URL sections used by the six outlets for soft content.
    static let softPathSegments = [
        "/showbiz", "/monden", "/vedete", "/stiri-mondene", "/lifestyle", "/life-style", "/horoscop", "/zodiac",
        "/astrologie", "/inedit", "/bfashion", "/retete", "/divertisment", "/entertainment", "/cancan",
        "/stiri-vedete", "/life/", "/timp-liber",
    ]

    /// Headline words (folded word prefixes) typical of zodiac and tabloid items.
    static let softTitleWords = [
        "horoscop", "zodia", "zodii", "zodiac", "nativii", "tarot", "numerologie", "vedeta", "vedete",
        "divorteaza", "s-a afisat", "tinuta", "decolteu", "costum de baie", "bikini",
        "logodnic", "influencer", "reteta", "retete", "trucul", "concurentul", "concurentii", "reality show",
    ]

    /// Soft clickbait openers (folded).
    static let clickbaitPhrases = [
        "nu o sa-ti vina sa crezi", "nu o sa iti vina sa crezi", "nu-ti vine sa crezi", "nu iti vine sa crezi",
        "ce a putut sa", "uite cum arata", "cum arata acum", "motivul pentru care", "iata ce", "iata cum",
        "ce s-a intamplat cu", "ai fi crezut", "imagini de senzatie", "detaliul care", "nimeni nu se astepta",
        "doar la kanal d", "afla din editia",
    ]
}

/// The quick filters above Latest and Astăzi.
public struct QuickFilters: Hashable, Sendable {
    /// "Fără advertoriale / monden".
    public var hardNewsOnly: Bool
    /// "Ascunde citite".
    public var hideRead: Bool
    /// "Fără clickbait": the only one remembered across launches; off by default.
    public var hideClickbait: Bool

    public init(hardNewsOnly: Bool = false, hideRead: Bool = false, hideClickbait: Bool = false) {
        self.hardNewsOnly = hardNewsOnly
        self.hideRead = hideRead
        self.hideClickbait = hideClickbait
    }

    public var isActive: Bool { hardNewsOnly || hideRead || hideClickbait }

    /// Whether `article` passes the filters; `isRead` comes from the app's state.
    public func allows(_ article: Article, isRead: Bool) -> Bool {
        if hideRead && isRead { return false }
        if hardNewsOnly && SoftNewsClassifier.isSoft(article) { return false }
        if hideClickbait && EditorialQualityAnalyzer.isLikelyClickbait(article) { return false }
        return true
    }
}

/// Author filter: bylines compared diacritic- and case-insensitively, ignoring extra spaces.
public enum AuthorFilter {
    public static func key(_ name: String) -> String {
        RomanianText.normalize(name).split(separator: " ").joined(separator: " ")
    }

    /// Same journalist, ignoring diacritics, case, spacing and middle initials ("Ion C. Popescu"
    /// is "Ion Popescu"); one name of a multi-author byline is enough.
    public static func matches(_ author: String?, name: String) -> Bool {
        guard let author else { return false }
        let wanted = significant(name)
        guard !wanted.isEmpty else { return false }
        return AuthorNormalizer.split(author).contains { significant($0) == wanted } || significant(author) == wanted
    }

    /// Name words without one-letter initials.
    static func significant(_ name: String) -> [String] {
        RomanianText.normalize(name).split(separator: " ").map(String.init).filter { $0.count > 1 }
    }
}
