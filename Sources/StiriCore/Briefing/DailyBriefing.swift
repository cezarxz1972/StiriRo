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
}

/// Editorial domains of the briefing.
public enum BriefingDomain: String, CaseIterable, Sendable, Identifiable, Hashable {
    case politic, economie, extern, socialSiguranta, sanatateEducatie, altele

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .politic: "Politic"
        case .economie: "Economie"
        case .extern: "Extern"
        case .socialSiguranta: "Social & Siguranță"
        case .sanatateEducatie: "Sănătate & Educație"
        case .altele: "Altele"
        }
    }

    public var symbolName: String {
        switch self {
        case .politic: "building.columns"
        case .economie: "chart.line.uptrend.xyaxis"
        case .extern: "globe.europe.africa"
        case .socialSiguranta: "shield.lefthalf.filled"
        case .sanatateEducatie: "cross.case"
        case .altele: "square.grid.2x2"
        }
    }

    /// Domain from the outlet category, refined by headline keywords for general news.
    public static func classify(_ article: Article) -> BriefingDomain {
        // Sport sections are never "hard" domains, whatever a homepage block labelled them.
        let path = article.url.path().lowercased()
        if article.category == .sport || path.contains("/sport") { return .altele }
        switch article.category {
        case .politica: return .politic
        case .economie: return .economie
        case .extern: return .extern
        case .sanatate, .educatie:
            // A minister's resignation is politics; a vaccination campaign or the BAC is not.
            let text = " " + SoftNewsClassifier.fold(article.title) + " "
            let political = ["demisi", "demite", "motiune", "partid", "coalitie", "alegeri", "remaniere"]
            return political.contains { text.contains(" " + $0) } ? .politic : .sanatateEducatie
        case .actualitate, .divers, .sport, .techStiinta:
            let text = " " + SoftNewsClassifier.fold(article.title + " " + article.summary) + " "
            func has(_ words: [String]) -> Bool { words.contains { text.contains(" " + $0) } }
            if has(politicWords) { return .politic }
            if has(externWords) { return .extern }
            if has(economieWords) { return .economie }
            switch article.category {
            case .actualitate: return .socialSiguranta
            default: return has(socialWords) ? .socialSiguranta : .altele
            }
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
    public let publishedAt: Date
    public let sources: [NewsSource]

    public var id: String { story.id }
    public var sourceCount: Int { sources.count }
}

public struct BriefingSection: Identifiable, Hashable, Sendable {
    public let domain: BriefingDomain
    public let items: [BriefingItem]
    public var id: BriefingDomain { domain }
}

public struct DailyBriefing: Hashable, Sendable {
    public let day: CalendarDay
    public let period: BriefingPeriod
    public let sections: [BriefingSection]
    public let generatedAt: Date

    public var isEmpty: Bool { sections.isEmpty }
    public var storyCount: Int { sections.reduce(0) { $0 + $1.items.count } }

    /// "Duminică, 13 decembrie 2026".
    public var dateTitle: String { EditorialDate.longDay(day) }

    /// Clean Markdown for notes, mail or Slack.
    public func markdown(author: (Article) -> String? = { $0.author }) -> String {
        var lines = ["# Briefing NewsRo — \(dateTitle) · \(period.label)", ""]
        lines.append("_Generat local la \(EditorialDate.clock(generatedAt)) · \(storyCount) știri_")
        for section in sections {
            lines += ["", "## \(section.domain.title)", ""]
            for item in section.items {
                var line = "- **\(Citation.escapeMarkdown(item.headline))**"
                if !item.summary.isEmpty { line += " — \(Citation.escapeMarkdown(item.summary))" }
                lines.append(line)
                var meta = [item.sources.map(\.displayName).joined(separator: ", ")]
                if item.sourceCount > 1 { meta.append("\(item.sourceCount) surse") }
                if let name = author(item.article) { meta.append(name) }
                meta.append(EditorialDate.clock(item.publishedAt))
                meta.append("[link](\(item.article.url.absoluteString))")
                lines.append("  " + meta.joined(separator: " · "))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Builds the briefing deterministically and locally from ranked stories: no network, no API.
public struct DailyBriefingBuilder: Sendable {
    public var maxPerDomain: Int
    public var maxOther: Int

    public init(maxPerDomain: Int = 6, maxOther: Int = 4) {
        self.maxPerDomain = maxPerDomain
        self.maxOther = maxOther
    }

    public func build(
        stories: [RankedStory],
        day: CalendarDay,
        period: BriefingPeriod,
        sources: Set<NewsSource> = Set(NewsSource.allCases),
        now: Date = .now
    ) -> DailyBriefing {
        let window = period.window(on: day)
        var candidates: [(item: BriefingItem, domain: BriefingDomain, rank: Double)] = []
        var seenArticles = Set<String>()
        for story in stories {
            let inWindow = story.allArticles.filter {
                window.contains($0.publishedAt) && sources.contains($0.source) && !SoftNewsClassifier.isSoft($0)
            }
            guard !inWindow.isEmpty, !SoftNewsClassifier.isSoft(story.lead) else { continue }
            // A story split across two clusters must not appear twice.
            guard inWindow.allSatisfy({ !seenArticles.contains($0.id) }) else { continue }
            seenArticles.formUnion(story.allArticles.map(\.id))
            let article = inWindow.contains(story.lead) ? story.lead : inWindow[0]
            var storySources: [NewsSource] = []
            for item in inWindow where !storySources.contains(item.source) { storySources.append(item.source) }
            let item = BriefingItem(
                story: story,
                article: article,
                headline: HeadlineCleaner.clean(article.title),
                summary: Self.bestSummary(inWindow, preferring: article),
                publishedAt: inWindow.map(\.publishedAt).min() ?? article.publishedAt,
                sources: storySources
            )
            // Cross-source coverage and homepage prominence first, recency only as a tie-breaker.
            let rank = story.breakdown.convergence + story.breakdown.prominence
                + Double(storySources.count) + 0.25 * story.breakdown.recency
            candidates.append((item, BriefingDomain.classify(article), rank))
        }

        var sections: [BriefingSection] = []
        for domain in BriefingDomain.allCases {
            let ranked = candidates.filter { $0.domain == domain }.sorted { a, b in
                if a.rank != b.rank { return a.rank > b.rank }
                if a.item.sourceCount != b.item.sourceCount { return a.item.sourceCount > b.item.sourceCount }
                if a.item.publishedAt != b.item.publishedAt { return a.item.publishedAt > b.item.publishedAt }
                return a.item.id < b.item.id
            }
            let limit = domain == .altele ? maxOther : maxPerDomain
            var picked: [BriefingItem] = []
            var pickedStems: [Set<String>] = []
            for candidate in ranked {
                // Distinct stories only: skip near-identical headlines the clusterer kept apart.
                let stems = RomanianText.stems(candidate.item.headline)
                if pickedStems.contains(where: { Self.jaccard($0, stems) >= 0.6 }) { continue }
                picked.append(candidate.item)
                pickedStems.append(stems)
                if picked.count == limit { break }
            }
            if !picked.isEmpty { sections.append(BriefingSection(domain: domain, items: picked)) }
        }
        return DailyBriefing(day: day, period: period, sections: sections, generatedAt: now)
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
