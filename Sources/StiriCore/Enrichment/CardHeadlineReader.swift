import Foundation

/// Gives the cards of a page ("Ediție pe dată", Briefing) that were found by their address alone their
/// real headline: reads the pages of those on screen at the polite pace of `SearchCardHydrationQueue`,
/// keeps what they say in SQLite, and hands it over for the same card.
///
/// A story read once, by whatever part of the app, is taken from SQLite. One its site no longer has is
/// read from the copy the Wayback Machine saved (`ArticleHydrator.card`).
@MainActor
public final class CardHeadlineReader {
    /// A page was read and stored: the story with its real headline, and the bylines now known.
    public var onRead: @MainActor (_ article: Article, _ authors: [String: String]) -> Void = { _, _ in }

    private let hydrator: ArticleHydrator
    private let store: ArticleStore?
    private let queue: SearchCardHydrationQueue

    public init(hydrator: ArticleHydrator, store: ArticleStore?, queue: SearchCardHydrationQueue = SearchCardHydrationQueue()) {
        self.hydrator = hydrator
        self.store = store
        self.queue = queue
        queue.read = { [weak self] article, isAsked in await self?.read(article, isAsked: isAsked) ?? .cancelled }
    }

    /// Another day: nothing of the one before goes on.
    public func begin() { queue.begin() }

    /// The first cards of the page, in order: read before anything scrolls.
    public func offer(_ cards: [Article]) {
        queue.offer(cards.prefix(SearchCardHydrationQueue.firstBatch).filter(\.needsTitleHydration))
    }

    /// A card came on screen.
    /// - Returns: whether its page is read here, so nobody else needs to ask for it.
    @discardableResult
    public func appeared(_ card: Article) -> Bool {
        guard card.needsTitleHydration else { return false }
        queue.appeared(card)
        return true
    }

    public func disappeared(_ id: String) { queue.disappeared(id) }

    /// The page is not in front, no window can be seen, or the Mac sleeps.
    public func setPaused(_ isPaused: Bool) {
        if isPaused { queue.pause() } else { queue.resume() }
    }

    /// The connection is back.
    public func retryFailed(_ cards: [Article]) { queue.retryFailed(cards) }

    public func state(of id: String) -> SearchCardHydrationQueue.State? { queue.state(of: id) }

    private func read(_ article: Article, isAsked: Bool) async -> SearchCardHydrationQueue.Outcome {
        if let known = await store?.enriching([article]).first, !known.needsTitleHydration {
            guard !Task.isCancelled else { return .cancelled }
            onRead(known, known.author.map { [known.id: $0] } ?? [:])
            return .done
        }
        switch await hydrator.card(article, isAsked: isAsked) {
        case .read(let result):
            // Stored even if nobody waits for it any more: the page has been read.
            let authors = await store?.storeHydrated([result.article], pageAuthors: [result.article.id: result.pageAuthor]) ?? [:]
            guard !Task.isCancelled else { return .cancelled }
            onRead(result.article, authors)
            return .done
        case .paused(let until): return .paused(until: until)
        case .failed(let isGone): return .failed(isGone: isGone)
        case .cancelled: return .cancelled
        }
    }
}

extension RankedStory {
    /// The same story, in the same place, with what the pages of its articles said.
    public func updated(with pages: [String: Article]) -> RankedStory {
        guard pages[lead.id] != nil || related.contains(where: { pages[$0.id] != nil }) else { return self }
        let replace = { (copy: Article) in pages[copy.id]?.merged(with: copy) ?? copy }
        return RankedStory(lead: replace(lead), related: related.map(replace), breakdown: breakdown, homepageRank: homepageRank)
    }
}
