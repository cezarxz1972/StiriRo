import Foundation

/// One editorial quote found in an article.
public struct ExtractedQuote: Sendable, Hashable, Identifiable {
    /// The quoted words, without the quotation marks.
    public var text: String
    /// Best-effort speaker from the surrounding sentence ("a declarat Ilie Bolojan").
    public var speaker: String?
    /// Index of the block the quote came from.
    public var blockIndex: Int

    public var id: String { RevisionDetector.key(text) }

    public init(text: String, speaker: String? = nil, blockIndex: Int) {
        self.text = text
        self.speaker = speaker
        self.blockIndex = blockIndex
    }
}

/// Local quote extraction for the Reader ("Citate"): `„…”`, `“…”`, `"…"` and `«…»` quotes from
/// the open article's text blocks, without air quotes (under 20 characters) or duplicates, with a
/// speaker hint when the sentence names one clearly. Pure Swift, no network.
public enum QuoteExtractor {
    /// Shorter quoted text is an air quote or a name ("„Mama”", "„bugetul”").
    public static let minimumLength = 20

    /// Opening mark → accepted closing marks.
    static let pairs: [Character: Set<Character>] = [
        "„": ["”", "“", "\""],
        "“": ["”"],
        "«": ["»"],
        "\"": ["\""],
    ]

    /// Verbs that attribute a quote ("…”, a declarat X" / "X a declarat: „…”").
    static let verbs = [
        "a declarat", "a spus", "a precizat", "a afirmat", "a adăugat", "a subliniat", "a explicat", "a transmis",
        "a scris", "a anunțat", "a menționat", "a arătat", "a completat", "a insistat", "a avertizat", "a răspuns",
        "a comentat", "a susținut", "a mai spus", "a mai precizat", "a mai declarat", "a mai adăugat", "a punctat",
        "a declarat pentru", "declară", "spune", "precizează", "afirmă", "explică", "adaugă", "subliniază",
    ]

    public static func extract(from blocks: [ArticleBlock]) -> [ExtractedQuote] {
        var seen = Set<String>()
        var quotes: [ExtractedQuote] = []
        for (index, block) in blocks.enumerated() {
            let found: [ExtractedQuote]
            switch block {
            case .paragraph(let text), .listItem(let text):
                found = extract(fromText: text, blockIndex: index)
            case .quote(let text):
                // A blockquote is a quote as a whole when it has no marks of its own.
                let inner = extract(fromText: text, blockIndex: index)
                if inner.isEmpty {
                    let cleaned = strippedMarks(HTMLText.collapseWhitespace(text))
                    found = cleaned.count >= minimumLength && cleaned.count <= 1200
                        ? [ExtractedQuote(text: cleaned, blockIndex: index)] : []
                } else {
                    found = inner
                }
            case .callout(_, let lines):
                found = lines.flatMap { extract(fromText: $0, blockIndex: index) }
            // A post shown in the article is its author's, not a statement to this outlet.
            case .heading, .image, .table, .embedCard:
                found = []
            }
            for quote in found where seen.insert(quote.id).inserted {
                quotes.append(quote)
            }
        }
        return quotes
    }

    /// Quotes inside one paragraph, with speaker hints.
    public static func extract(fromText raw: String, blockIndex: Int = 0) -> [ExtractedQuote] {
        let text = HTMLText.collapseWhitespace(raw)
        let characters = Array(text)
        var quotes: [ExtractedQuote] = []
        var index = 0
        while index < characters.count {
            let character = characters[index]
            guard let closers = pairs[character], isOpening(characters, at: index) else {
                index += 1
                continue
            }
            // Find the matching closing mark, skipping nested «…» inside „…”.
            var cursor = index + 1
            var nested: Character?
            var end: Int?
            while cursor < characters.count {
                let current = characters[cursor]
                if let open = nested {
                    if pairs[open]?.contains(current) == true { nested = nil }
                } else if closers.contains(current), current != "\"" || isClosing(characters, at: cursor) {
                    end = cursor
                    break
                } else if current == "«" || (current == "“" && character == "„" && !closers.contains(current)) {
                    nested = current
                }
                cursor += 1
            }
            guard let end else {
                index += 1
                continue
            }
            let inner = String(characters[(index + 1)..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if inner.count >= minimumLength, inner.contains(" ") {
                let before = String(characters[..<index])
                let after = String(characters[(end + 1)...])
                quotes.append(ExtractedQuote(text: inner, speaker: speaker(before: before, after: after), blockIndex: blockIndex))
            }
            index = end + 1
        }
        return quotes
    }

    // MARK: Speaker hints

    /// "…”, a declarat ministrul Finanțelor, Alexandru Nazare." / "Ilie Bolojan a declarat: „…”"
    /// / "Potrivit lui Ion Pop, „…”" / "Ion Pop: „…”".
    static func speaker(before: String, after: String) -> String? {
        let afterSentence = String(after.prefix { $0 != "." && $0 != "!" && $0 != "?" && $0 != "„" && $0 != "“" }.prefix(160))
        let afterFolded = afterSentence.lowercased()
        // After the quote: ", a declarat X".
        for verb in verbs.sorted(by: { $0.count > $1.count }) {
            guard let range = afterFolded.range(of: verb) else { continue }
            let prefix = afterFolded[..<range.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: " ,–—-"))
            guard prefix.isEmpty || prefix == "a" || prefix.count <= 3 else { continue }
            let offset = afterFolded.distance(from: afterFolded.startIndex, to: range.upperBound)
            let tail = String(afterSentence.dropFirst(offset))
            var cleanedTail = tail
            // "a declarat pentru Digi24 Ion Pop" → skip the outlet.
            if verb.hasSuffix("pentru") { cleanedTail = String(tail.drop { $0 != " " }.dropFirst()) }
            if let name = name(inClause: cleanedTail) { return name }
        }
        // Before the quote: last sentence only.
        let sentenceStart = before.lastIndex(where: { $0 == "." || $0 == "!" || $0 == "?" || $0 == "”" }).map { before.index(after: $0) }
        let clause = String(before[(sentenceStart ?? before.startIndex)...]).trimmingCharacters(in: .whitespaces)
        let folded = clause.lowercased()
        if let range = folded.range(of: "potrivit lui ", options: .backwards) ?? folded.range(of: "conform lui ", options: .backwards) {
            let offset = folded.distance(from: folded.startIndex, to: range.upperBound)
            if let name = capitalizedRun(in: String(clause.dropFirst(offset)), fromStart: true) { return name }
        }
        // "Ion Pop a declarat: „…”" / "a declarat Ion Pop: „…”"
        for verb in verbs.sorted(by: { $0.count > $1.count }) {
            guard let range = folded.range(of: " " + verb, options: .backwards) ?? (folded.hasPrefix(verb) ? folded.range(of: verb) : nil)
            else { continue }
            let headOffset = folded.distance(from: folded.startIndex, to: range.lowerBound)
            let head = String(clause.prefix(headOffset))
            if let name = capitalizedRun(in: head, fromStart: false) { return name }
            let tailOffset = folded.distance(from: folded.startIndex, to: range.upperBound)
            let tail = String(clause.dropFirst(tailOffset))
            if let name = name(inClause: tail) { return name }
        }
        // "Ion Pop: „…”"
        if clause.hasSuffix(":") {
            let head = String(clause.dropLast())
            if head.split(separator: " ").count <= 6, let name = capitalizedRun(in: head, fromStart: false) { return name }
        }
        return nil
    }

    /// The speaker named in a clause after a verb: a comma part made only of capitalized words
    /// wins ("ministrul Finanțelor, Alexandru Nazare" → "Alexandru Nazare"), else the first run
    /// of capitalized words of the first part ("premierul Ilie Bolojan" → "Ilie Bolojan").
    static func name(inClause clause: String) -> String? {
        let parts = clause.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let first = parts.first else { return nil }
        for part in parts.prefix(3) {
            let words = part.split(separator: " ")
            if (2...4).contains(words.count), words.allSatisfy(isNameWord) { return words.joined(separator: " ") }
        }
        return capitalizedRun(in: first, fromStart: false, firstRun: true)
    }

    /// A run of 2–4 capitalized words (or one capitalized word of 4+ letters): the first run, or
    /// the last one when `fromStart` is false and `firstRun` is false.
    static func capitalizedRun(in text: String, fromStart: Bool, firstRun: Bool = false) -> String? {
        let words = text.split(whereSeparator: { $0 == " " || $0 == "," || $0 == ":" || $0 == ";" || $0 == "(" || $0 == ")" })
            .map(String.init)
        var runs: [[String]] = []
        var current: [String] = []
        for (position, word) in words.enumerated() {
            if isNameWord(word) {
                current.append(word.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:")))
            } else {
                if !current.isEmpty { runs.append(current); current = [] }
                if fromStart && position == 0 { return nil }
            }
            if fromStart && !runs.isEmpty { break }
        }
        if !current.isEmpty { runs.append(current) }
        let valid = runs.filter { run in
            (2...4).contains(run.count) || (run.count == 1 && run[0].count >= 4 && !isSentenceStarter(run[0]) && !isCommonNoun(run[0]))
        }
        guard var pick = (fromStart || firstRun) ? valid.first : valid.last else { return nil }
        // "Premierul Ilie Bolojan" at a sentence start: the role is not part of the name.
        if pick.count >= 3, let role = pick.first.map(RomanianText.normalize), role.hasSuffix("ul") || role.hasSuffix("le") {
            pick.removeFirst()
        }
        return pick.prefix(4).joined(separator: " ")
    }

    static func isNameWord(_ word: some StringProtocol) -> Bool {
        let core = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"'„”“«»()"))
        guard let first = core.first, first.isUppercase, core.count >= 2 else { return false }
        // All-caps acronyms (PSD, ANAF) are organizations, not people, unless short initials.
        let letters = core.filter(\.isLetter)
        if letters.count >= 3, letters.allSatisfy(\.isUppercase) { return false }
        return core.allSatisfy { $0.isLetter || $0 == "-" || $0 == "." || $0 == "'" }
    }

    /// Capitalized function words that start sentences, never a speaker on their own.
    static func isSentenceStarter(_ word: String) -> Bool {
        ["Este", "Acesta", "Aceasta", "Potrivit", "Conform", "Totodată", "Astfel", "Însă", "Insa", "Apoi", "Atunci", "Acum",
         "Pentru", "Dacă", "Daca", "După", "Dupa", "Iar", "Mai", "Sunt", "Vom", "Noi", "Ei", "Ele", "Eu", "Tu", "Dar"]
            .contains(word)
    }

    /// A capitalized noun with a definite article ("Documentul", "Ministerul", "Președintele")
    /// is an institution or a thing, never a person's name on its own.
    static func isCommonNoun(_ word: String) -> Bool {
        let folded = RomanianText.normalize(word)
        return folded.hasSuffix("ul") || folded.hasSuffix("ului") || folded.hasSuffix("le") || folded.hasSuffix("lor")
    }

    // MARK: Marks

    /// A straight `"` opens only at a word start (after space / start / opening punctuation).
    static func isOpening(_ characters: [Character], at index: Int) -> Bool {
        guard characters[index] == "\"" else { return true }
        guard index + 1 < characters.count, !characters[index + 1].isWhitespace else { return false }
        return index == 0 || characters[index - 1].isWhitespace || "([:—–-".contains(characters[index - 1])
    }

    /// A straight `"` closes only at a word end.
    static func isClosing(_ characters: [Character], at index: Int) -> Bool {
        index > 0 && !characters[index - 1].isWhitespace
    }

    static func strippedMarks(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: "„”“\"«» ").union(.whitespacesAndNewlines))
    }

    // MARK: Copying

    /// `„…” — Sursă, Autor (DD.MM.YYYY HH:mm) | URL` (the author is omitted when unknown).
    public static func citation(_ quote: ExtractedQuote, article: Article, author: String?, date: VerifiedDate? = nil) -> String {
        var credit = article.source.displayName
        if let author = AuthorNormalizer.normalize(author), !author.isEmpty { credit += ", \(author)" }
        return "„\(quote.text)” — \(credit)\(Citation.moment(date ?? article.verifiedDate)) | \(article.url.absoluteString)"
    }

    /// Every quote as a Markdown document: heading, blockquotes with speakers, source line.
    public static func markdown(_ quotes: [ExtractedQuote], article: Article, author: String?, title: String? = nil,
                                date: VerifiedDate? = nil) -> String {
        let headline = HeadlineCleaner.collapse(title ?? article.title)
        var lines = ["## Citate — \(Citation.escapeMarkdown(headline))", ""]
        var credit = article.source.displayName
        if let author = AuthorNormalizer.normalize(author) { credit += ", \(author)" }
        let printed = EditorialDate.numeric(date ?? article.verifiedDate).map { " · \($0)" } ?? ""
        lines.append("_\(Citation.escapeMarkdown(credit))\(printed)_ · <\(article.url.absoluteString)>")
        for quote in quotes {
            lines.append("")
            lines.append("> „\(Citation.escapeMarkdown(quote.text))”")
            if let speaker = quote.speaker { lines.append(">"); lines.append("> — \(Citation.escapeMarkdown(speaker))") }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
