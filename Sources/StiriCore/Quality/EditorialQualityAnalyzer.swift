import Foundation
import Synchronization

/// How much a headline baits instead of informing, 0–100, with the reasons in Romanian.
public struct ClickbaitVerdict: Sendable, Hashable {
    public let score: Int
    public let reasons: [String]

    public init(score: Int, reasons: [String]) {
        self.score = min(100, max(0, score))
        self.reasons = reasons
    }

    public var isLikelyClickbait: Bool { score >= EditorialQualityAnalyzer.clickbaitThreshold }
}

/// How well an article is documented, from its own text.
public struct FactualDensity: Sendable, Hashable {
    public enum Level: Int, Sendable, Hashable, Comparable {
        case brief, standard, documented

        public var label: String {
            switch self {
            case .brief: "Scurt"
            case .standard: "Standard"
            case .documented: "Documentat / Detaliat"
            }
        }

        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    public let wordCount: Int
    public let quoteCount: Int
    /// Figures: amounts, percentages, counts (years and dates excluded).
    public let numberCount: Int
    /// Distinct institutions named as sources, plus "comunicat de presă".
    public let officialSourceCount: Int

    public init(wordCount: Int, quoteCount: Int, numberCount: Int, officialSourceCount: Int) {
        self.wordCount = wordCount
        self.quoteCount = quoteCount
        self.numberCount = numberCount
        self.officialSourceCount = officialSourceCount
    }

    public var level: Level {
        if wordCount < 150 { return .brief }
        let evidence = min(quoteCount, 4) + min(numberCount / 2, 4) + min(officialSourceCount, 3)
        if wordCount >= 400, evidence >= 4 { return .documented }
        if wordCount >= 280, evidence >= 7 { return .documented }
        return .standard
    }
}

/// Local, rule-based reading of editorial quality: no model and no network. Works on the headline
/// as written, since capitals and punctuation are half of the bait.
public enum EditorialQualityAnalyzer {
    public static let clickbaitThreshold = 40

    /// Hype adjectives by folded word start. "Cutremurător" is hype, "cutremur" is an earthquake.
    private static let hype: [(prefix: String, points: Int)] = [
        ("halucinant", 42), ("incredibil", 42), ("socant", 42), ("cutremurator", 42), ("cutremuratoare", 42), ("senzational", 42), ("ireal", 42),
        ("infiorator", 35), ("naucitor", 42), ("uluitor", 40), ("devastator", 25), ("devastatoare", 25), ("terifiant", 30), ("scandalos", 25),
    ]

    /// Phrases that withhold the news to earn the click.
    private static let teasers: [(phrase: String, points: Int)] = [
        ("nu o sa crezi", 55), ("n o sa crezi", 55), ("nu ti vine sa crezi", 50), ("nu o sa ti vina sa crezi", 55), ("nu iti vine sa crezi", 50),
        ("vezi ce a", 42), ("vezi ce s a", 42), ("vezi cum a", 40), ("vezi cine", 40), ("afla cine", 42), ("afla ce", 40), ("afla cum", 25), ("afla de ce", 40),
        ("ce s a intamplat de fapt", 45), ("ce s a intamplat dupa", 30), ("ce a urmat", 25), ("motivul incredibil", 25), ("motivul pentru care", 15),
        ("anuntul momentului", 45), ("anuntul care schimba tot", 45), ("toti romanii trebuie sa stie", 50), ("trebuie sa stie toti", 40), ("trebuie sa stii", 20),
        ("a ramas fara cuvinte", 40), ("au ramas fara cuvinte", 40), ("a lasat pe toata lumea", 40), ("a uimit pe toata lumea", 40), ("toata lumea vorbeste", 35),
        ("secretul pe care", 30), ("nimeni nu se astepta", 40), ("nimeni nu s ar fi asteptat", 40), ("a facut praf", 30), ("face furori", 25), ("uite ce", 30),
        ("ce au gasit", 20), ("detaliul care", 25), ("bomba momentului", 45), ("lovitura de teatru", 25), ("a rupt tacerea", 30),
    ]

    /// A bomb is a bomb next to these; elsewhere "BOMBĂ" is hype.
    private static let realBomb = ["alerta", "amenintare", "razboi", "dezamorsa", "genisti", "exploz", "deton", "aviatie", "atomic", "nuclear", "artizanal",
                                   "colet", "geamantan", "evacua", "pirotehn", "proiectil", "kg", "kilograme", "neexplodat", "masina", "atentat"]

    /// Things that really are devastating.
    private static let disasters = ["cutremur", "seism", "incendi", "inundat", "uragan", "taifun", "explozi", "tornad", "furtun", "viitur", "razboi", "atac"]

    public static func clickbait(title: String) -> ClickbaitVerdict {
        guard !title.isEmpty else { return ClickbaitVerdict(score: 0, reasons: []) }
        // What someone said is news, however colourful: quoted words do not count against the outlet.
        let own = withoutQuotes(title)
        let rawWords = own.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let folded = rawWords.map(RomanianText.normalize)
        let text = " " + RomanianText.normalize(own).split(separator: " ").joined(separator: " ") + " "
        var score = 0
        var reasons: [String] = []

        var hypeScore = 0
        for (raw, word) in zip(rawWords, folded) {
            let isShouted = raw.count >= 4 && raw.allSatisfy { !$0.isLowercase }
            if let match = hype.first(where: { word.hasPrefix($0.prefix) }) {
                let isLiteral = match.prefix.hasPrefix("devasta") && disasters.contains { text.contains(" " + $0) }
                guard !isLiteral else { continue }
                hypeScore += match.points + (isShouted ? 15 : 0)
                reasons.append("Cuvânt senzaționalist: „\(raw)”")
            } else if word == "bomba", !realBomb.contains(where: { text.contains(" " + $0) }), isShouted || text.hasPrefix(" bomba ") {
                hypeScore += 45
                reasons.append("Cuvânt senzaționalist: „\(raw)”")
            }
        }
        score += min(65, hypeScore)

        var teaserScore = 0
        for teaser in teasers where text.contains(" " + teaser.phrase + " ") {
            teaserScore += teaser.points
            reasons.append("Ascunde informația: „\(teaser.phrase)”")
        }
        score += min(65, teaserScore)

        if title.contains("!!") || title.contains("?!") || title.contains("!?") {
            score += title.contains("!!!") || title.contains("?!") ? 40 : 25
            reasons.append("Punctuație excesivă")
        } else if title.hasSuffix("!") {
            score += 5
        }
        if own.trimmingCharacters(in: .whitespaces).hasSuffix("…") || title.hasSuffix("...") {
            score += 12
            reasons.append("Titlu neterminat")
        }
        // Whole headlines in capitals (acronyms and labels aside).
        let long = rawWords.filter { $0.count >= 5 }
        if long.count >= 4, long.count(where: { $0.allSatisfy { !$0.isLowercase } }) * 3 >= long.count * 2 {
            score += 20
            reasons.append("Titlu scris cu majuscule")
        }

        // Verifiable facts in the headline soften borderline cases.
        if score > 0, score < 60 {
            var facts = 0
            if RomanianEntityExtractor.entities(title: own).contains(where: { $0.type == .institution }) { facts += 1 }
            if own.contains(/\d/) { facts += 1 }
            score -= facts * 6
        }
        return ClickbaitVerdict(score: score, reasons: reasons)
    }

    /// Lists ask this for every row each time they are filtered, so answers are remembered (a
    /// bounded set of headlines, dropped whole when full).
    public static func isLikelyClickbait(_ article: Article) -> Bool {
        if let known = answers.withLock({ $0[article.title] }) { return known }
        let answer = clickbait(title: article.title).isLikelyClickbait
        answers.withLock { known in
            if known.count >= 2000 { known.removeAll(keepingCapacity: true) }
            known[article.title] = answer
        }
        return answer
    }

    private static let answers = Mutex<[String: Bool]>([:])

    /// The headline without the text inside „…", «…», "…".
    private static func withoutQuotes(_ title: String) -> String {
        title.replacing(/„[^”"“]*[”"“]|«[^»]*»|“[^”]*”|"[^"]*"/, with: " ")
    }

    // MARK: Density

    public static func density(of content: ExtractedArticle) -> FactualDensity {
        let texts = content.blocks.flatMap { block -> [String] in
            switch block {
            case .paragraph, .listItem, .quote, .heading, .table, .callout: block.textParts
            // A caption or somebody else's post is not the outlet's reporting.
            case .image, .embedCard: []
            }
        }
        return density(text: texts.joined(separator: "\n"), quoteCount: QuoteExtractor.extract(from: content.blocks).count)
    }

    static func density(text: String, quoteCount: Int) -> FactualDensity {
        let words = text.split(whereSeparator: \.isWhitespace).count { $0.contains(where: \.isLetter) }
        var numbers = 0
        for match in text.matches(of: /\d+(?:[.,]\d+)*/) {
            let digits = match.output.filter(\.isNumber)
            // Years, clock times and dates locate the story; they do not document it.
            if digits.count == 4, digits.hasPrefix("19") || digits.hasPrefix("20"), digits.count == match.output.count { continue }
            let next = text[match.range.upperBound...].prefix(12)
            if next.hasPrefix(":") || match.range.lowerBound > text.startIndex && text[text.index(before: match.range.lowerBound)] == ":" { continue }
            let month = RomanianText.normalize(String(next)).split(separator: " ").first.map(String.init) ?? ""
            if ["ianuarie", "februarie", "martie", "aprilie", "mai", "iunie", "iulie", "august", "septembrie", "septembri", "octombrie", "noiembrie", "decembrie"]
                .contains(where: { month.count >= 3 && $0.hasPrefix(month) && (month != "mai" || digits.count <= 2) }) { continue }
            numbers += 1
        }
        var official = RomanianEntityExtractor.entities(title: "", summary: String(text.prefix(12_000))).count { $0.type == .institution }
        let folded = RomanianText.normalize(text)
        if folded.contains("comunicat") { official += 1 }
        return FactualDensity(wordCount: words, quoteCount: quoteCount, numberCount: numbers, officialSourceCount: official)
    }
}
