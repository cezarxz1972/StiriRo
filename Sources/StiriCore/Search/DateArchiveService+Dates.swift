import Foundation

/// Stories an outlet's files leave in doubt: only their own page says when they appeared.
///
/// Observator and Kanal D date a story by its last edit. One edited on a later day is found by its
/// number, which falls among the day's; but numbers are given when writing begins, so of 336 such
/// stories checked in Dec 2026 a third had appeared on another day. NewsRo therefore opens their
/// pages (a dozen for a usual day), shows those that belong to the day, and files the others under
/// their own.
extension DateArchiveService {
    /// Most pages opened to date one outlet's stories of a day.
    static let confirmedLimit = 60

    private enum Look: Sendable {
        case dated(Article)
        /// No longer on the site, or a page without a date (a section the address now leads to).
        case gone
        case unanswered
    }

    /// Adds the stories of `doubtful` that are of this day, by their own page.
    /// - Returns: whether every one of them is settled.
    func confirm(_ doubtful: [Article], on day: CalendarDay, source: NewsSource, into box: PartialArticles) async -> Bool {
        let listed = Set(await box.articles.map(\.id))
        // Earlier versions indexed such stories under the estimated day.
        let estimated = await store?.articles(on: day, source: source).filter { $0.effectiveDatePrecision == .day } ?? []
        var seen = listed, open: [Article] = [], strangers = Set<String>()
        for story in doubtful + estimated where seen.insert(story.id).inserted {
            if DateArchiveProvider.isArticle(story.url, source: source) { open.append(story) } else { strangers.insert(story.id) }
        }
        // Pages read before.
        if let store, !open.isEmpty {
            let known = await store.settlingDates(open).filter { $0.effectiveDatePrecision > .day }
            let ofDay = known.filter { day.contains($0.publishedAt) }, ids = Set(known.map(\.id))
            await box.add(ofDay)
            strangers.formUnion(ids.subtracting(ofDay.map(\.id)))
            open.removeAll { ids.contains($0.id) }
        }
        for id in strangers { await store?.forgetDate(of: id) }
        await box.add([], dropped: strangers)
        guard !open.isEmpty else { return true }

        // Advertising last.
        let queue = (open.filter { !$0.isNoise } + open.filter(\.isNoise)).prefix(Self.confirmedLimit)
        await box.add([], note: queue.count == 1 ? "data exactă a unei știri" : "data exactă a \(RomanianCount.format(queue.count, one: "știre", many: "știri"))")
        var isSettled = queue.count == open.count
        let pages = pages
        await withTaskGroup(of: (Article, Look).self) { group in
            var waiting = queue.makeIterator()
            func addNext() {
                guard let story = waiting.next() else { return }
                group.addTask { (story, await Self.look(at: story, pages: pages)) }
            }
            for _ in 0..<4 { addNext() }
            while let (story, look) = await group.next() {
                switch look {
                case .dated(let found):
                    if day.contains(found.publishedAt) {
                        await box.add([found])
                    } else {
                        await store?.indexMetadata([found])
                        await box.add([], dropped: [story.id])
                    }
                case .gone:
                    await store?.forgetDate(of: story.id)
                    await box.add([], dropped: [story.id])
                case .unanswered: isSettled = false
                }
                if Task.isCancelled { group.cancelAll(); break }
                addNext()
            }
        }
        return isSettled && !Task.isCancelled
    }

    @concurrent private nonisolated static func look(at story: Article, pages: any HTTPFetching) async -> Look {
        do {
            let html = String(decoding: try await pages.data(from: story.url), as: UTF8.self)
            // The estimate says nothing: the page's date counts, on whatever day it falls.
            var undated = story
            undated.datePrecision = .unknown
            let found = ArticleHydrator.apply(PageMetadataParser.parse(html: html, url: story.url), to: undated)
            return found.hasVerifiedDate ? .dated(found) : .gone
        } catch {
            return HTTPClient.isGone(error) ? .gone : .unanswered
        }
    }
}
