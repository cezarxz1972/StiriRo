import Foundation

/// What has to be known before a plan can be written: the outlet's own names for a journalist and
/// for a subject.
extension ArchiveSearchService {
    /// How long the lists of topics and of journalists of stirileprotv.ro are good for: 20,000 and
    /// some 120 addresses, of which few ever change.
    private static let topicListLife: TimeInterval = 30 * 24 * 3600
    private static let authorListLife: TimeInterval = 24 * 3600
    /// A plan written without one of the lists is written again after this long.
    private static let makeshiftLife: TimeInterval = 30

    /// nil when a lookup the plan needs could not be made.
    func plan(source: NewsSource, query: SearchQuery, hints: ArchiveHints, now: Date) async -> ArchivePlan? {
        let key = PlanKey(source: source, words: SearchMatcher.terms(query.text), mode: query.mode, period: query.period, subsites: query.subsites, isBrowsing: query.isBrowsing)
        plans.removeAll { $0.until <= now }
        if let known = plans.first(where: { $0.key == key }) { return known.plan }
        var lookups = ArchivePlanner.Lookups()
        if !query.isBrowsing, query.mode == .author || source == .protv {
            guard let found = await lookUp(source: source, name: query.trimmed, isAuthor: query.mode == .author, period: query.period, hints: hints, now: now) else { return nil }
            lookups = found
        }
        var plan = ArchivePlanner.plan(source: source, query: query, lookups: lookups, now: now)
        let again = now.addingTimeInterval(Self.makeshiftLife)
        if lookups.isUnanswered { plan.incompleteUntil = again }
        plans.append((key, plan, lookups.isWhole ? .distantFuture : again))
        if plans.count > 40 { plans.removeFirst(10) }
        return plan
    }

    private func lookUp(source: NewsSource, name: String, isAuthor: Bool, period: ArchiveDateFilter, hints: ArchiveHints, now: Date) async -> ArchivePlanner.Lookups? {
        var lookups = ArchivePlanner.Lookups()
        let client = client
        switch source {
        case .hotnews:
            guard let url = ArchiveSearchProvider.hotNewsAuthorLookupURL(name: name) else { return lookups }
            guard let data = try? await client.data(from: url, within: perSourceTimeout) else { return nil }
            lookups.hotNewsAuthor = ArchiveSearchProvider.hotNewsAuthorTerm(in: data, name: name)
        case .protv:
            let words = SearchMatcher.terms(name)
            // Without the list the words typed are tried as they are.
            do {
                let list = try await sitemaps.read(ProTVArchiveService.topicListURL, closedSince: nil, life: Self.topicListLife, now: now)
                var topics = ProTVArchiveService.topics(in: ProTVArchiveService.topicSlugs(in: list), words: words, years: Self.years(of: period, now: now))
                // Not every topic is on the list.
                let typed = words.joined(separator: "-")
                if !topics.whole.contains(typed) { topics.whole.insert(typed, at: topics.ofTheYears) }
                lookups.topics = topics
            } catch {
                lookups.isWhole = false
                if !HTTPClient.isGone(error) { lookups.isUnanswered = true }
            }
            // A full name typed among all fields may be a reporter's: headlines never carry it, so only
            // their own page finds what they signed.
            guard isAuthor || words.count > 1 else { return lookups }
            // The list finds people by surname alone; full names work without it, so a failure is no obstacle.
            do {
                let known = try await authorPages(named: name, now: now)
                // Among all fields only a person counts: "pro-tv-1" is the newsroom's own page.
                lookups.knownSlugs = isAuthor ? known.slugs : known.slugs.filter { !$0.hasPrefix("pro-tv") }
                lookups.hasNoAuthorPage = known.isMissing
                if known.slugs.isEmpty, !known.isMissing { lookups.unlistedAuthor = name }
            } catch {
                lookups.isWhole = false
                if !HTTPClient.isGone(error) { lookups.isUnanswered = true }
            }
        case .observator:
            // The address ends in a number: from the outlet's list, or for someone newer from one of
            // their stories.
            lookups.observatorAuthorPages = ObservatorAuthors.pages(of: name)
            for story in (lookups.observatorAuthorPages.isEmpty ? hints.signedStories[.observator] ?? [] : []).prefix(2) {
                guard let data = try? await client.data(from: story, within: perSourceTimeout) else { continue }
                if let page = Self.observatorAuthorPage(in: String(decoding: data, as: UTF8.self), name: name) {
                    lookups.observatorAuthorPages = [page]
                    break
                }
            }
        case .digi24, .kanald:
            // An address found once is not guessed again: at Kanal D each guess is ten seconds.
            guard let store else { return lookups }
            let known = await store.authorPages(named: name, of: source, now: now)
            lookups.knownSlugs = known.slugs
            lookups.hasNoAuthorPage = known.isMissing
            if known.slugs.isEmpty, !known.isMissing { lookups.unlistedAuthor = name }
        default:
            guard source.isWordPress, let url = WordPressSite(source.homepageURL).usersURL(name: name) else { return lookups }
            // Many sites close their author list: the author's feed is used then.
            if let data = try? await client.data(from: url, within: perSourceTimeout) {
                lookups.wordPressAuthor = WordPressSite.authorID(in: data, name: name)
            }
        }
        return lookups
    }

    /// The years a period touches; nil without a beginning.
    static func years(of period: ArchiveDateFilter, now: Date) -> ClosedRange<Int>? {
        guard let start = period.start else { return nil }
        let first = CalendarDay(containing: start).year
        return first...max(first, CalendarDay(containing: (period.end ?? now).addingTimeInterval(-1)).year)
    }

    /// `/autori/iulia-iancu-id133.html` of the journalist, from one of their stories.
    static func observatorAuthorPage(in html: String, name: String) -> URL? {
        for match in MarkupScan.matches(of: /\/autori\/([a-z0-9\-]+-id\d+)\.html/, startingWith: "/autori/", in: html, limit: 8) {
            guard let person = AuthorNormalizer.name(fromAuthorSlug: String(match.output.1)), AuthorQueryResolver.matches(person, query: name) else { continue }
            return URL(string: "https://observatornews.ro/autori/\(match.output.1).html")
        }
        return nil
    }

    // MARK: Journalists of Știrile ProTV

    /// The pages this name has on stirileprotv.ro: remembered from before (`author_pages`), without a
    /// request, else from the site's own list, which is then remembered whole. nil when neither says.
    private func authorPages(named name: String, now: Date) async throws -> ArticleStore.AuthorPages {
        if let store {
            let known = await store.authorPages(named: name, of: .protv, now: now)
            if !known.slugs.isEmpty || known.isMissing { return known }
        }
        let entries = try await sitemaps.read(ProTVArchiveService.authorListURL, closedSince: nil, life: Self.authorListLife, now: now)
        let listed = ProTVArchiveService.authorSlugs(in: entries)
        if let store, authorListKeptAt.map({ now.timeIntervalSince($0) > Self.authorListLife }) ?? true {
            authorListKeptAt = now
            await store.recordAuthorPages(listed, of: .protv, now: now)
        }
        return ArticleStore.AuthorPages(slugs: AuthorQueryResolver.slugs(in: listed, matching: name))
    }

    /// Remembers what a journalist's address turned out to be, so that it is never guessed again.
    func learnAuthorPage(at index: Int, of plan: ArchivePlan, source: NewsSource, positions: [ArchiveCursor.Position], now: Date) async {
        guard let store, let slug = plan.routes[index].authorSlug else { return }
        if !positions[index].isMissing {
            // Known ones are refreshed once a search, new ones kept.
            if positions[index].reads == 1 { await store.recordAuthorPages([slug], of: source, now: now) }
        } else if let name = plan.unlistedAuthor {
            // Several routes may read the same address, each its own years.
            let guesses = Dictionary(grouping: plan.routes.indices.filter { plan.routes[$0].authorSlug != nil }) { plan.routes[$0].authorSlug }
            if guesses.values.allSatisfy({ $0.contains { positions[$0].isMissing } }) { await store.recordNoAuthorPage(name, of: source, now: now) }
        } else {
            await store.forgetAuthorPage(slug, of: source)
        }
    }
}
