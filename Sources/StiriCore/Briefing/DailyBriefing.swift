import Foundation

/// Which part of the day the briefing covers (Bucharest time).
public enum BriefingPeriod: String, CaseIterable, Sendable, Identifiable, Hashable {
    /// 00:00–13:00.
    case morning
    /// 13:00–24:00.
    case evening
    /// 00:00–24:00.
    case allDay

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .morning: "Dimineața"
        case .evening: "Seara"
        case .allDay: "Toată ziua"
        }
    }

    /// The period that fits `date`: morning before 13:00, evening after.
    public static func current(at date: Date = .now) -> BriefingPeriod {
        EditorialDate.hour(date) < 13 ? .morning : .evening
    }

    /// Half-open window [start, end) of this period on `day`.
    public func window(on day: CalendarDay) -> Range<Date> {
        // DST days are 23 or 25 hours long: derive 13:00 from the calendar, not from seconds.
        let thirteen = CalendarDay.calendar.date(bySettingHour: 13, minute: 0, second: 0, of: day.start)
            ?? day.start.addingTimeInterval(13 * 3600)
        switch self {
        case .morning: return day.start..<thirteen
        case .evening: return thirteen..<day.nextStart
        case .allDay: return day.start..<day.nextStart
        }
    }

    /// Whether an article belongs to this half of `day`. One that has only a day (the archives of
    /// 2008-2010 print no hour) belongs to both halves: which one is not known.
    public func covers(_ article: Article, on day: CalendarDay) -> Bool {
        article.effectiveDatePrecision == .day ? day.contains(article.publishedAt) : window(on: day).contains(article.publishedAt)
    }
}

/// Editorial domains of the briefing, in page order.
public enum BriefingDomain: String, CaseIterable, Sendable, Identifiable, Hashable {
    case politica, economie, actualitate, extern, sanatate, educatie, techStiinta, sport, altele

    public var id: String { rawValue }

    /// The sidebar category with the same name and symbol.
    private var category: NewsCategory {
        switch self {
        case .politica: .politica
        case .economie: .economie
        case .actualitate: .actualitate
        case .extern: .extern
        case .sanatate: .sanatate
        case .educatie: .educatie
        case .techStiinta: .techStiinta
        case .sport: .sport
        case .altele: .divers
        }
    }

    public var title: String { category.displayName }
    public var symbolName: String { category.symbolName }

    /// Sport and miscellaneous news get fewer lines than the hard-news domains.
    var isSecondary: Bool { self == .sport || self == .altele }

    /// Domain from the outlet category, refined by headline keywords for general news.
    public static func classify(_ article: Article) -> BriefingDomain {
        // Sport sections are never "hard" domains, whatever a homepage block labelled them.
        let path = article.url.path().lowercased()
        if article.category == .sport || path.contains("/sport") { return .sport }
        switch article.category {
        case .politica: return .politica
        case .economie: return .economie
        case .extern: return .extern
        case .techStiinta: return .techStiinta
        case .sanatate, .educatie:
            // A minister's resignation is politics; a vaccination campaign or the BAC is not.
            let text = " " + SoftNewsClassifier.fold(article.title) + " "
            let political = ["demisi", "demite", "motiune", "partid", "coalitie", "alegeri", "remaniere"]
            if political.contains(where: { text.contains(" " + $0) }) { return .politica }
            return article.category == .sanatate ? .sanatate : .educatie
        case .actualitate, .divers, .sport:
            let text = " " + SoftNewsClassifier.fold(article.title + " " + article.summary) + " "
            func has(_ words: [String]) -> Bool { words.contains { text.contains(" " + $0) } }
            if has(politicWords) { return .politica }
            if has(externWords) { return .extern }
            if has(economieWords) { return .economie }
            if article.category == .actualitate { return .actualitate }
            return has(socialWords) ? .actualitate : .altele
        }
    }

    static let politicWords = [
        "guvern", "premier", "prim ministr", "parlament", "senat", "deputat", "senator", "camera deputatilor",
        "psd", "pnl", "usr ", "udmr", "partid", "coalitie", "motiune", "presedinte", "presedintel", "cotroceni",
        "ministr", "alegeri", "prezidential", "ccr ", "curtea constitutional", "ordonanta de urgenta",
    ]
    static let economieWords = [
        "buget", "tva", "taxa", "taxe", "impozit", "inflati", "bnr", "curs valutar", "euro ", "salari", "pensii", "pensia ", "pensiil",
        "preturi", "pretul", "scumpir", "deficit", "bursa", "investiti", "economi", "energie", "carburant",
        "facturi", "anaf", "fmi ", "pib",
    ]
    static let externWords = [
        "ucraina", "rusia", "kiev", "moscova", "kremlin", "putin", "zelenski", "trump", "casa alba", "sua ",
        "nato", "israel", "gaza", "iran", "china", "beijing", "germania", "franta", "bruxelles", "comisia europeana",
        "republica moldova", "republicii moldova", "maia sandu", "chisinau", "ungaria", "bulgaria", "serbia",
    ]
    static let socialWords = [
        "accident", "politi", "jandarm", "isu ", "incendiu", "cutremur", "cod galben", "cod portocaliu", "cod rosu",
        "anm ", "meteo", "spital", "medic", "sanatat", "scoal", "elevi", "profesor", "dna", "diicot", "procuror",
        "arestat", "retinut", "crima", "ucis", "victim", "trafic", "drum", "autostrad", "cfr", "tren ", "trenul",
    ]
}

/// One story in the briefing.
public struct BriefingItem: Identifiable, Hashable, Sendable {
    public let story: RankedStory
    /// The article the line refers to (opened on click).
    public let article: Article
    public let headline: String
    public let summary: String
    /// The selected outlets that covered the story in the chosen window.
    public let sources: [NewsSource]

    public var id: String { story.id }
    public var sourceCount: Int { sources.count }
    public var publishedAt: Date { article.publishedAt }

    /// "14:05" in Bucharest time, or nil when the outlet's archive only gives the day: an
    /// estimate is never printed as a real time.
    public var clock: String? {
        article.effectiveDatePrecision > .day ? EditorialDate.clock(article.publishedAt) : nil
    }
}

public struct BriefingSection: Identifiable, Hashable, Sendable {
    public let domain: BriefingDomain
    public let items: [BriefingItem]
    public var id: BriefingDomain { domain }
}

/// The key stories of one Bucharest day and time window, from the chosen outlets.
public struct DailyBriefing: Hashable, Sendable {
    public let day: CalendarDay
    public let period: BriefingPeriod
    public let scope: BriefingScope
    public let sections: [BriefingSection]
    /// Articles per outlet in this day and window, whichever outlets are selected.
    public let articleCounts: [NewsSource: Int]
    public let generatedAt: Date

    public init(day: CalendarDay, period: BriefingPeriod, scope: BriefingScope, sections: [BriefingSection] = [],
                articleCounts: [NewsSource: Int] = [:], generatedAt: Date = .now) {
        self.day = day
        self.period = period
        self.scope = scope
        self.sections = sections
        self.articleCounts = articleCounts
        self.generatedAt = generatedAt
    }

    public var isEmpty: Bool { sections.isEmpty }
    public var storyCount: Int { sections.reduce(0) { $0 + $1.items.count } }

    /// "Astăzi, 22 Decembrie" or "15 Februarie 2023".
    public func dateTitle(now: Date = .now) -> String {
        guard day == CalendarDay(containing: now) else { return day.title }
        return "Astăzi, " + day.title.dropLast(5)
    }

    /// "Observator · Seara · 12 știri" or "Toate sursele (6) · Toată ziua · 24 de subiecte".
    public var subtitle: String { "\(scope.title) · \(period.label) · \(countText)" }

    /// One outlet publishes articles; several outlets cover subjects.
    private var countText: String {
        if scope.sources.count == 1 { return RomanianCount.format(storyCount, one: "știre", many: "știri") }
        return RomanianCount.format(storyCount, one: "subiect", many: "subiecte")
    }

    /// Clean Markdown for notes, mail or Slack.
    public func markdown(author: (Article) -> String? = { $0.author }) -> String {
        var lines = ["# Briefing NewsRO — \(day.title) (\(period.label) · \(Citation.escapeMarkdown(scope.listing)))", ""]
        lines.append("_Generat local la \(EditorialDate.numeric(generatedAt)) · \(countText)_")
        for section in sections {
            lines += ["", "## \(section.domain.title)", ""]
            for item in section.items {
                var line = "- **\(Citation.escapeMarkdown(item.headline))**"
                if !item.summary.isEmpty { line += " — \(Citation.escapeMarkdown(item.summary))" }
                lines.append(line)
                // The linked article's outlet first, then the others that covered the story.
                let names = [item.article.source] + item.sources.filter { $0 != item.article.source }
                var meta = [names.map { Citation.escapeMarkdown($0.displayName) }.joined(separator: ", ")]
                if item.sourceCount > 1 { meta.append("\(item.sourceCount) surse") }
                if let name = author(item.article) { meta.append(Citation.escapeMarkdown(name)) }
                meta.append(item.clock ?? "fără oră exactă")
                meta.append(Citation.markdownLink(item.article, title: "link"))
                lines.append("  " + meta.joined(separator: " · "))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Suggested file name without extension: "NewsRO-Briefing-2023-02-15-Observator".
    public var exportName: String { "NewsRO-Briefing-\(day.iso)-\(scope.fileComponent)" }
}

/// Builds the briefing deterministically and locally from ranked stories: no network, no API.
///
/// Stories are ranked by the caller against the end of the chosen day (`DateEdition.rank`), and
/// every window is computed on that day, so a past day never decays with the current time.
public struct DailyBriefingBuilder: Sendable {
    public var maxPerDomain: Int
    /// Limit for Sport and Diverse.
    public var maxSecondary: Int

    public init(maxPerDomain: Int = 6, maxSecondary: Int = 4) {
        self.maxPerDomain = maxPerDomain
        self.maxSecondary = maxSecondary
    }

    /// - Parameters:
    ///   - targetDate: any moment of the wanted Bucharest day.
    ///   - selectedSourceIDs: raw ids of the wanted outlets; nil = all of `availableSources`.
    ///   - subsites: the wanted parts of the Știrile ProTV site; empty = all of it. A chosen part is
    ///     shown whole, its soft news included.
    ///   - availableSources: the outlets the user has enabled.
    public func build(
        stories: [RankedStory],
        targetDate: Date = .now,
        period: BriefingPeriod,
        selectedSourceIDs: Set<String>? = nil,
        subsites: Set<String> = [],
        availableSources: [NewsSource] = NewsSource.allCases,
        hideClickbait: Bool = false,
        now: Date = .now
    ) -> DailyBriefing {
        let day = CalendarDay(containing: targetDate)
        let scope = BriefingScope(selection: BriefingSourceSelection(sourceIDs: selectedSourceIDs, subsites: subsites), available: availableSources)
        let selected = Set(scope.sources), available = Set(availableSources)
        // One outlet has the page to itself, so it gets twice the lines.
        let depth = scope.sources.count == 1 ? 2 : 1
        let scorer = ImportanceScorer()

        var counts: [NewsSource: Int] = [:]
        var candidates: [BriefingDomain: [Candidate]] = [:]
        var seenArticles = Set<String>()
        for story in stories {
            let inWindow = story.allArticles.filter { article in
                let isChosenPart = !scope.subsites.isEmpty && article.source == .protv
                if isChosenPart, !ProTVEcosystemRegistry.contains(article.url, in: scope.subsites) { return false }
                return period.covers(article, on: day) && available.contains(article.source)
                    && (isChosenPart || !SoftNewsClassifier.isSoft(article))
                    && !(hideClickbait && EditorialQualityAnalyzer.isLikelyClickbait(article))
            }
            // A story split across two clusters must not appear (or count) twice.
            guard !inWindow.isEmpty, inWindow.allSatisfy({ !seenArticles.contains($0.id) }) else { continue }
            seenArticles.formUnion(story.allArticles.map(\.id))
            for article in inWindow { counts[article.source, default: 0] += 1 }

            let covering = inWindow.filter { selected.contains($0.source) }
            guard let first = covering.first else { continue }
            // The ranked lead when it qualifies, else a copy with a real headline.
            let article = covering.contains(story.lead) ? story.lead : covering.first { !$0.isPlaceholderTitle } ?? first
            var storySources: [NewsSource] = []
            for item in covering where !storySources.contains(item.source) { storySources.append(item.source) }
            // Coverage among the selected outlets and homepage prominence first, recency only as
            // a tie-breaker.
            let rank = scorer.convergence(covering) + story.breakdown.prominence
                + Double(storySources.count) + 0.25 * story.breakdown.recency
            candidates[BriefingDomain.classify(article), default: []]
                .append(Candidate(story: story, article: article, covering: covering, sources: storySources, rank: rank))
        }

        var sections: [BriefingSection] = []
        for domain in BriefingDomain.allCases {
            let ranked = (candidates[domain] ?? []).sorted { a, b in
                if a.rank != b.rank { return a.rank > b.rank }
                if a.sources.count != b.sources.count { return a.sources.count > b.sources.count }
                if a.article.publishedAt != b.article.publishedAt { return a.article.publishedAt > b.article.publishedAt }
                return a.story.id < b.story.id
            }
            let limit = (domain.isSecondary ? maxSecondary : maxPerDomain) * depth
            var picked: [BriefingItem] = []
            var pickedStems: [Set<String>] = []
            for candidate in ranked {
                // Distinct stories only: skip near-identical headlines the clusterer kept apart.
                let headline = HeadlineCleaner.clean(candidate.article.title)
                let stems = RomanianText.stems(headline)
                if pickedStems.contains(where: { Self.jaccard($0, stems) >= 0.6 }) { continue }
                picked.append(BriefingItem(
                    story: candidate.story,
                    article: candidate.article,
                    headline: headline,
                    summary: Self.bestSummary(candidate.covering, preferring: candidate.article),
                    sources: candidate.sources
                ))
                pickedStems.append(stems)
                if picked.count == limit { break }
            }
            if !picked.isEmpty { sections.append(BriefingSection(domain: domain, items: picked)) }
        }
        return DailyBriefing(day: day, period: period, scope: scope, sections: sections, articleCounts: counts, generatedAt: now)
    }

    /// A story in the window. Its text is only cleaned if it makes the page.
    private struct Candidate {
        let story: RankedStory
        let article: Article
        let covering: [Article]
        let sources: [NewsSource]
        let rank: Double
    }

    /// The most informative summary in the cluster: the lead's when it says more than the
    /// headline, else the longest other one; cut to one or two sentences.
    static func bestSummary(_ articles: [Article], preferring lead: Article) -> String {
        func useful(_ article: Article) -> String? {
            let summary = HeadlineCleaner.clean(article.summary)
            guard summary.count >= 40 else { return nil }
            let foldedSummary = SoftNewsClassifier.fold(summary), foldedTitle = SoftNewsClassifier.fold(article.title)
            if foldedSummary.hasPrefix(foldedTitle) && foldedSummary.count < foldedTitle.count + 20 { return nil }
            return summary
        }
        if let summary = useful(lead) { return HeadlineCleaner.briefSummary(summary) }
        let others = articles.filter { $0.id != lead.id }.compactMap(useful).sorted { a, b in
            a.count != b.count ? a.count > b.count : a < b
        }
        return others.first.map { HeadlineCleaner.briefSummary($0) } ?? ""
    }

    static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty || !b.isEmpty else { return 0 }
        return Double(a.intersection(b).count) / Double(a.union(b).count)
    }
}
