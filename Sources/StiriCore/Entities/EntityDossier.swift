import Foundation

/// „Dosar: [Nume]": what the local archive holds about one person, institution or place.
public struct EntityDossier: Sendable, Hashable {
    public struct Outlet: Sendable, Hashable, Identifiable {
        public let source: NewsSource
        public let count: Int
        public var id: NewsSource { source }

        public init(source: NewsSource, count: Int) {
            self.source = source
            self.count = count
        }
    }

    public struct Quote: Sendable, Hashable, Identifiable {
        public let quote: ExtractedQuote
        public let article: Article
        public var id: String { article.id + "|" + quote.id }

        public init(quote: ExtractedQuote, article: Article) {
            self.quote = quote
            self.article = article
        }
    }

    public static let articleLimit = 200
    public static let quoteLimit = 40

    public let entity: NamedEntity
    /// All indexed articles that name it (`articles` holds the newest `articleLimit`).
    public let totalCount: Int
    public let firstDate: Date
    public let lastDate: Date
    /// Most coverage first.
    public let outlets: [Outlet]
    /// Newest first.
    public let articles: [Article]
    public let quotes: [Quote]

    public init(entity: NamedEntity, totalCount: Int, firstDate: Date, lastDate: Date, outlets: [Outlet], articles: [Article], quotes: [Quote]) {
        self.entity = entity
        self.totalCount = totalCount
        self.firstDate = firstDate
        self.lastDate = lastDate
        self.outlets = outlets
        self.articles = articles
        self.quotes = quotes
    }

    /// "12 dec. 2026 – 21 dec. 2026", or one day.
    public var dateSpan: String {
        let first = Self.day(firstDate), last = Self.day(lastDate)
        return first == last ? last : "\(first) – \(last)"
    }

    static func day(_ date: Date) -> String {
        let day = CalendarDay(containing: date)
        let months = ["ian.", "feb.", "mar.", "apr.", "mai", "iun.", "iul.", "aug.", "sept.", "oct.", "nov.", "dec."]
        return "\(day.day) \(months[min(max(day.month, 1), 12) - 1]) \(day.year)"
    }

    // MARK: Quotes

    /// Quotes in one article whose speaker is this entity (its surname for a person, its name or an
    /// acronym for an institution).
    static func quotes(of entity: NamedEntity, in article: Article, extracted: ExtractedArticle?) -> [Quote] {
        guard entity.type != .location else { return [] }
        var found = QuoteExtractor.extract(from: extracted?.blocks ?? [])
        // Headlines quote too: „Ilie Bolojan: „Nu vom crește taxele"".
        found += QuoteExtractor.extract(fromText: article.title) + QuoteExtractor.extract(fromText: article.summary)
        var seen = Set<String>()
        return found.filter { quote in
            guard let speaker = quote.speaker, isSpeaker(speaker, entity) else { return false }
            return seen.insert(quote.id).inserted
        }.map { Quote(quote: $0, article: article) }
    }

    static func isSpeaker(_ speaker: String, _ entity: NamedEntity) -> Bool {
        let words = RomanianText.normalize(speaker).split(separator: " ").map(String.init)
        let name = entity.norm.split(separator: " ").map(String.init)
        guard let surname = name.last, !words.isEmpty else { return false }
        if entity.type == .person {
            guard words.last == surname else { return false }
            // Another person with the same surname is not this one.
            return words.count == 1 || words.first == name.first || name.contains(words[words.count - 2])
        }
        return EntityGazetteer.key(words) == EntityGazetteer.key(name) || words == name
    }

    // MARK: Export

    /// The dossier as Markdown, ready to paste into a document.
    public func markdown(now: Date = .now) -> String {
        func escape(_ text: String) -> String {
            text.replacing("\\", with: "\\\\").replacing("[", with: "\\[").replacing("]", with: "\\]").replacing("\n", with: " ")
        }
        var lines = ["# Dosar: \(escape(entity.display))", "",
                     "\(entity.type.label) · \(RomanianCount.format(totalCount, one: "articol", many: "articole")) · \(dateSpan)", "",
                     "_Exportat din \(Brand.name) la \(Self.day(now))._", ""]
        if !quotes.isEmpty {
            lines += ["## Declarații & Citate atribuite", ""]
            for item in quotes {
                lines += ["> „\(item.quote.text.replacing("\n", with: " "))”", ">",
                          "> — \(escape(item.quote.speaker ?? entity.display)), [\(item.article.source.displayName)](\(item.article.url.absoluteString)), \(Self.day(item.article.publishedAt))", ""]
            }
        }
        lines += ["## Acoperire pe redacții", "", "| Redacție | Articole |", "| --- | ---: |"]
        lines += outlets.map { "| \(escape($0.source.displayName)) | \($0.count) |" }
        lines += ["", "## Cronologie articole", ""]
        var day: String?
        for article in articles {
            let current = Self.day(article.publishedAt)
            if current != day {
                if day != nil { lines.append("") }
                lines += ["### \(current)", ""]
                day = current
            }
            lines.append("- [\(escape(article.title))](\(article.url.absoluteString)) · \(article.source.displayName)")
        }
        if totalCount > articles.count { lines += ["", "_Sunt afișate cele mai noi \(articles.count) din \(totalCount) articole._"] }
        return lines.joined(separator: "\n") + "\n"
    }
}
