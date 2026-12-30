import Foundation

/// What an archive search shows out of everything it found: the filters and the order applied,
/// the numbers above the list, and which stories only their own page can place.
public struct ArchiveResults: Sendable {
    /// Filtered (words, outlet, part of the site, period, "Doar video") and sorted.
    public var articles: [Article] = []
    /// Per outlet, whatever outlet is selected.
    public var counts: [NewsSource: Int] = [:]
    public var totalAcrossSources = 0
    /// Among `articles`.
    public var videoCount = 0
    /// Oldest and newest known day among `articles`.
    public var firstDay: CalendarDay?
    public var lastDay: CalendarDay?
    /// Left out only because a fact is missing (date in a period search, video in "Doar video",
    /// byline in an author search), newest first.
    public var undecided: [Article] = []

    public init() {}

    /// - Parameters:
    ///   - local: ids of matches from the local index (their words, also in the body, are known to match).
    ///   - checksWords: `found` is everything of a day, whatever the words: they are checked here.
    ///   - places: the date a story was listed by before its page gave the exact time. It keeps its place
    ///     in the list while it stays on the same day, so completing a card never moves it.
    public static func build(_ found: [Article], local: Set<String>, query: SearchQuery, checksWords: Bool = false, places: [String: Date] = [:]) -> ArchiveResults {
        var results = ArchiveResults()
        let words = query.wordsOnly
        var everyOutlet = query
        everyOutlet.sources = []
        var shown: [Article] = []
        // A story and the page of its clip ("/video/play/…") share their headline: the story stays.
        let clips = found.contains { ProTVArchiveService.isVideoPage($0.url) }
        let stories = clips ? Set(found.lazy.filter { $0.source == .protv && !ProTVArchiveService.isVideoPage($0.url) }.map { URLCanonicalizer.slug(of: $0.url) }) : []
        for article in found {
            if clips, ProTVArchiveService.isVideoPage(article.url), stories.contains(URLCanonicalizer.slug(of: article.url)) { continue }
            guard query.period == .allTime || !article.hasVerifiedDate || query.period.contains(article.publishedAt) else { continue }
            guard query.subsites.isEmpty || article.source != .protv || ProTVEcosystemRegistry.contains(article.url, in: query.subsites) else { continue }
            var isUndecided = !article.hasVerifiedDate && query.period != .allTime
            // Outlets matched "Toate" themselves (often on the body); titles and bylines are ours to check.
            if query.mode != .all || checksWords, !local.contains(article.id), !SearchMatcher.matchesWords(article, query: words),
               !(query.mode == .author && AuthorQueryResolver.matches(article.taggedPerson, query: query.trimmed)) {
                guard query.mode != .title, article.author.map(AuthorNormalizer.isDesk) ?? true else { continue }
                isUndecided = true
            }
            // Its headline or a list of others may have the name; only its page says who signed it.
            if article.pendingAuthorVerification == true, query.mode == .author { isUndecided = true }
            if query.videoOnly, !article.showsVideo {
                guard article.hasVideo == nil else { continue }
                isUndecided = true
            }
            let isInOutlet = query.sources.isEmpty || query.sources.contains(article.source)
            if isUndecided {
                if isInOutlet { results.undecided.append(article) }
                continue
            }
            results.counts[article.source, default: 0] += 1
            results.totalAcrossSources += 1
            guard isInOutlet else { continue }
            shown.append(article)
            if article.showsVideo { results.videoCount += 1 }
        }
        results.articles = SearchMatcher.sorted(shown, query: query) { article in
            guard let place = places[article.id], CalendarDay(containing: place) == CalendarDay(containing: article.publishedAt) else { return article.publishedAt }
            return place
        }
        results.undecided.sort { ($0.publishedAt, $0.id) > ($1.publishedAt, $1.id) }
        let dates = shown.lazy.filter(\.hasVerifiedDate).map(\.publishedAt)
        results.firstDay = dates.min().map(CalendarDay.init(containing:))
        results.lastDay = dates.max().map(CalendarDay.init(containing:))
        return results
    }

    /// The same, off the calling actor.
    @concurrent public static func built(_ found: [Article], local: Set<String>, query: SearchQuery, checksWords: Bool, places: [String: Date] = [:]) async -> ArchiveResults {
        build(found, local: local, query: query, checksWords: checksWords, places: places)
    }

    /// "Apr 2020 – Dec 2026", "Dec 2026"; nil when no date is known.
    public var spanText: String? {
        guard let firstDay, let lastDay else { return nil }
        func month(_ day: CalendarDay) -> String { "\(CalendarDay.shortMonthNames[day.month - 1].capitalized) \(day.year)" }
        let first = month(firstDay), last = month(lastDay)
        return first == last ? first : "\(first) – \(last)"
    }

    /// "96 articole · 34 video · Apr 2020 – Dec 2026".
    public var summary: String {
        [RomanianCount.format(articles.count, one: "articol", many: "articole"),
         videoCount > 0 ? "\(videoCount) video" : nil, spanText].compactMap { $0 }.joined(separator: " · ")
    }
}

/// What the search is reading: "Cercetare profundă Știrile ProTV · pagina 4 + arhiva 2021–2022 · 64 știri (28 video)".
public enum ArchiveProgress {
    /// While a journalist's stories are looked for: "Căutare autor „Adriana Stere” · 2021 · Știrile ProTV:
    /// pagina 15 · verificare arhivă & semnături… · 64 știri". The years being read stand in the notes when
    /// several are read side by side.
    /// - Parameter isVerifying: stories wait for their own page to say who signed them.
    public static func author(_ name: String, period: ArchiveDateFilter, statuses: [NewsSource: SourceHarvestStatus], order: [NewsSource], isVerifying: Bool, found: Int) -> String {
        let busy = order.filter { statuses[$0]?.state == .loading }
        var parts = ["Căutare autor „\(name)”"]
        if period != .allTime { parts.append(period.label) }
        parts += busy.prefix(2).map { source in [source.displayName, statuses[source]?.note].compactMap { $0 }.joined(separator: ": ") }
        if busy.count > 2 { parts.append(busy.count == 3 ? "încă o sursă" : "încă \(busy.count - 2) surse") }
        if isVerifying || busy.isEmpty { parts.append("verificare arhivă & semnături…") }
        parts.append(RomanianCount.format(found, one: "știre", many: "știri"))
        return parts.joined(separator: " · ")
    }

    /// Why a reporter has nothing in a year: "Pagina de autor de la Știrile ProTV trece de la 1 mar 2021 la
    /// 9 mar 2023." nil when no page was read around it.
    public static func gapText(_ gaps: [(source: NewsSource, gap: ArchiveGap)]) -> String? {
        let known = gaps.filter { $0.gap.before != nil || $0.gap.after != nil }
        guard let (source, gap) = known.first(where: { $0.gap.before != nil && $0.gap.after != nil }) ?? known.first else { return nil }
        let page = "Pagina de autor de la \(source.displayName)"
        return switch (gap.before, gap.after) {
        case (let before?, let after?): "\(page) trece direct de la \(before.queryText) la \(after.queryText)."
        case (nil, let after?): "\(page) începe cu \(after.queryText)."
        case (let before?, nil): "\(page) se oprește la \(before.queryText)."
        case (nil, nil): nil
        }
    }

    public static func line(_ statuses: [NewsSource: SourceHarvestStatus], order: [NewsSource], isDeep: Bool, results: ArchiveResults) -> String {
        let busy = order.filter { statuses[$0]?.state == .loading }
        func part(_ source: NewsSource) -> String {
            [source.displayName, statuses[source]?.note].compactMap { $0 }.joined(separator: " ")
        }
        var parts = [isDeep ? "Cercetare profundă" : "Se caută în arhive"]
        if busy.count == 1, let source = busy.first {
            parts[0] += " " + source.displayName
            if let note = statuses[source]?.note { parts.append(note) }
        } else {
            parts += busy.prefix(2).map(part)
            if busy.count > 2 { parts.append(busy.count == 3 ? "încă o sursă" : "încă \(busy.count - 2) surse") }
        }
        let count = RomanianCount.format(results.articles.count, one: "știre", many: "știri")
        parts.append(results.videoCount > 0 ? "\(count) (\(results.videoCount) video)" : count)
        return parts.joined(separator: " · ")
    }

    /// "~45s", rounded up to five seconds; "~3 min" for a longer pause the site itself asked for.
    static func soon(_ date: Date, now: Date = .now) -> String {
        let left = max(1, date.timeIntervalSince(now))
        return left > 120 ? "~\(Int((left / 60).rounded(.up))) min" : "~\(Int((left / 5).rounded(.up)) * 5)s"
    }

    /// Why a list of stirileprotv.ro is not read right now: "pauză scurtă cerută de site, revine în ~45s".
    static func pausedPages(until date: Date, now: Date = .now) -> String { "pauză scurtă cerută de site, revine în \(soon(date, now: now))" }

    /// Above the results while the live lists of Știrile ProTV rest: what is shown comes from
    /// elsewhere, and the rest is on its way.
    public static func withoutLivePages(until date: Date, now: Date = .now) -> String {
        "Rezultate din arhiva locală & sitemap-uri Pro TV · " + (date > now ? "paginarea live revine în \(soon(date, now: now))" : "paginarea live poate continua")
    }

    /// The first full minute after a moment: "05:53".
    static func time(_ date: Date) -> String {
        let time = Calendar.current.dateComponents([.hour, .minute], from: date.addingTimeInterval(59))
        return String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)
    }

    /// One outlet's archive of one day: "Arhivă Știrile ProTV · 14 mai 2012 · pagina 10118 · 18 articole găsite".
    public static func line(_ source: NewsSource, on day: CalendarDay, note: String?, found: Int) -> String {
        ["Arhivă \(source.displayName)", "\(day.day) \(CalendarDay.monthNames[day.month - 1]) \(day.year)", note,
         RomanianCount.format(found, one: "articol găsit", many: "articole găsite")].compactMap { $0 }.joined(separator: " · ")
    }

    /// The outlet a day's progress line speaks of: the one still read page by page, else the only
    /// one left. nil while several answer at once (their chips say it).
    public static func slowest(_ statuses: [NewsSource: SourceArchiveStatus], notes: [NewsSource: String]) -> NewsSource? {
        let busy = statuses.filter { $0.value == .loading }.map(\.key)
        return busy.first { notes[$0] != nil } ?? (busy.count == 1 ? busy.first : nil)
    }
}
