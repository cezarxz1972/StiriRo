import StiriCore
import SwiftUI

/// The pictures of a page in reading order. When a card appears, the ones just after it are fetched
/// into the disk cache, so they are there when their cards arrive.
@MainActor
final class UpcomingImages {
    /// About two rows of cards.
    private static let count = 8

    private var urls: [URL?] = []
    private var positions: [String: Int] = [:]
    private var furthest = -1
    private var isScheduled = false
    /// The first cards can appear before their page is known here.
    private var early: [String] = []

    func show(_ articles: [Article]) {
        urls = articles.map(\.imageURL)
        positions = Dictionary(articles.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        furthest = -1
        let waiting = early
        early = []
        for id in waiting { appeared(id) }
    }

    func appeared(_ id: String) {
        guard let position = positions[id] else {
            if positions.isEmpty { early.append(id) }
            return
        }
        // Scrolling back up shows pictures already fetched.
        guard position > furthest else { return }
        furthest = position
        guard !isScheduled else { return }
        isScheduled = true
        // Once for all the cards of a row.
        Task {
            isScheduled = false
            let next = urls.dropFirst(furthest + 1).prefix(Self.count).compactMap { $0 }
            await ImagePipeline.shared.prefetch(next)
        }
    }
}

private struct UpcomingImagesKey: EnvironmentKey {
    static let defaultValue: UpcomingImages? = nil
}

extension EnvironmentValues {
    var upcomingImages: UpcomingImages? {
        get { self[UpcomingImagesKey.self] }
        set { self[UpcomingImagesKey.self] = newValue }
    }
}

private struct FetchesImagesAhead: ViewModifier {
    let articles: [Article]
    private let imagesState = State<UpcomingImages>(initialValue: UpcomingImages())

    init(articles: [Article]) { self.articles = articles }

    func body(content: Content) -> some View {
        content
            .environment(\.upcomingImages, imagesState.wrappedValue)
            .onChange(of: articles.map(\.id), initial: true) { imagesState.wrappedValue.show(articles) }
    }
}

extension View {
    /// Fetches the pictures of the next cards while the page is read. `articles` in reading order.
    func fetchesImagesAhead(_ articles: [Article]) -> some View {
        modifier(FetchesImagesAhead(articles: articles))
    }
}
