import Foundation

/// What else knows the stories of Știrile ProTV while its site holds its lists back: the index on this
/// Mac, then the Wayback Machine, which is another site and has a limit of its own. Each is asked once
/// in a search. The month files are routes like any other (`ArchivePlanner`), with their own pause.
extension ArchiveSearchService {
    struct Substitution {
        var articles: [Article]
        var note: String
        var isFree = false
    }

    /// Most lists whose saved copies are read, and most copies of one of them.
    private static let savedLists = 2, savedCopies = 4
    /// Saved stories opened in one search.
    private static let savedStories = 8
    /// The Wayback Machine takes its time; what it gave until then is kept.
    private static let patience: Duration = .seconds(30)

    /// The first of them that has something new to give; nil when all were asked.
    func substitute(for plan: ArchivePlan, cursor: inout ArchiveCursor, query: SearchQuery, now: Date) async -> Substitution? {
        for kind in ArchiveCursor.Substitute.allCases where !Task.isCancelled && cursor.substitutes.insert(kind).inserted {
            let found = switch kind {
            case .index: await indexed(query)
            case .savedLists: await savedLists(of: plan, cursor: cursor, query: query, now: now)
            case .savedStories: await savedStories(for: plan, cursor: cursor, query: query, now: now)
            }
            if let found, !found.articles.isEmpty { return found }
        }
        return nil
    }

    private func indexed(_ query: SearchQuery) async -> Substitution? {
        guard let store else { return nil }
        var local = query
        local.sources = [.protv]
        return Substitution(articles: await store.searchIndex(local, limit: 200).map(\.article).filter { !ProTVArchiveService.isForeign($0.url) }, note: "arhiva locală", isFree: true)
    }

    /// Copies of the same pages: a reporter's own, a subject's, or "Ultimele știri" of a period. A copy
    /// shows the newest stories of the day it was made, so a few of them spread over the period.
    private func savedLists(of plan: ArchivePlan, cursor: ArchiveCursor, query: SearchQuery, now: Date) async -> Substitution? {
        guard let recovery else { return nil }
        let routes = plan.routes.indices.filter { index in
            guard case .listing(let listing) = plan.routes[index].kind, !listing.isVideoArchive, !cursor.positions[index].isDone else { return false }
            // Of a list of everything only a few headlines would have the words.
            return plan.routes[index].words.isEmpty && (query.mode != .author || plan.routes[index].author != nil || plan.routes[index].taggedPerson != nil)
        }
        let first = max(query.period.start ?? ProTVTimeline.firstDay.start, ProTVTimeline.firstDay.start), end = min(query.period.end ?? now, now)
        guard first < end else { return nil }
        let found = Found(), period = query.period
        for index in routes.prefix(Self.savedLists) where !Task.isCancelled {
            let route = plan.routes[index]
            guard case .listing(let listing) = route.kind, let page = listing.endpoints(1).first?.url else { continue }
            let start = max(first, listing.begins?.start ?? first)
            guard start < end else { continue }
            // Closer together than a week, two copies would hold the same stories.
            let count = min(Self.savedCopies, max(1, Int(end.timeIntervalSince(start) / (7 * 24 * 3600))))
            let days = (0..<count).map { CalendarDay(containing: end.addingTimeInterval(-end.timeIntervalSince(start) * Double($0) / Double(count))) }
            _ = await withTimeout(Self.patience) {
                await recovery.copies(of: page, around: days, now: now) { html in
                    await found.add(Self.savedStories(on: html, route: route).filter { Self.isWithin(period, $0) })
                }
            }
        }
        return Substitution(articles: await found.stories, note: "copii ale listelor din Wayback Machine")
    }

    /// The dated stories of a saved list; what an old layout does not date is left out.
    nonisolated static func savedStories(on html: String, route: ArchiveRoute, source: NewsSource = .protv) -> [Article] {
        let stories = ArchiveSearchProvider.parse(Data(html.utf8), format: .html, source: source)
            .filter { $0.hasVerifiedDate && (source == .protv ? ProTVArchiveService.isStory($0.url) : DateArchiveProvider.isArticle($0.url, source: source)) }
        return claimed(stories, by: route, author: route.author.map { AuthorQueryResolver.heading(authorPage: html, query: $0) ?? AuthorQueryResolver.typedName($0) })
    }

    /// Stories the archive saved, found by the words of their address and dated by their own page:
    /// for the years before the month files, or while those rest as well.
    private func savedStories(for plan: ArchivePlan, cursor: ArchiveCursor, query: SearchQuery, now: Date) async -> Substitution? {
        guard let recovery, query.mode != .author else { return nil }
        let hasFiles = plan.routes.indices.contains { index in
            guard case .sitemaps = plan.routes[index].kind else { return false }
            return cursor.positions[index].isDone || cursor.positions[index].reads > 0
        }
        let today = CalendarDay(containing: now)
        let first = max(query.period.firstDay ?? ProTVTimeline.firstDay, ProTVTimeline.firstDay)
        let last = min(query.period.lastDay ?? today, hasFiles ? ProTVArchiveService.firstSitemapMonth.adding(days: -1) : today)
        guard first <= last else { return nil }
        let found = Found(), words = SearchMatcher.terms(query.text)
        _ = await withTimeout(Self.patience) {
            await recovery.recover(from: first, to: last, words: words, known: { _ in [] }, limit: Self.savedStories, now: now) { await found.add([$0]) }
        }
        return Substitution(articles: await found.stories, note: "știri salvate de Wayback Machine")
    }

    private actor Found {
        private(set) var stories: [Article] = []
        func add(_ more: [Article]) { stories += more }
    }
}
