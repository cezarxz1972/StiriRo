import Foundation

/// Deduplicates articles and groups cross-source coverage of the same event
/// (`EditorialClusterEngine`). Used by Astăzi, Ediție pe dată, „Breaking acum", „Cine a dat primul"
/// and the speed score, so they always agree on what one story is.
public struct StoryClusterer: Sendable {
    public let configuration: RankingConfiguration
    private let engine: EditorialClusterEngine

    public init(configuration: RankingConfiguration = .default) {
        self.configuration = configuration
        engine = EditorialClusterEngine(configuration: configuration)
    }

    /// Returns clusters of articles; each inner array covers one story.
    public func cluster(_ input: [Article]) -> [[Article]] {
        let articles = deduplicate(input)
        guard !articles.isEmpty else { return [] }
        return engine.groups(articles).map { group in group.map { articles[$0] } }
    }

    /// Removes same-URL items and near-identical headlines from the same outlet (keeps the newest).
    public func deduplicate(_ input: [Article]) -> [Article] {
        var byID: [String: Article] = [:]
        byID.reserveCapacity(input.count)
        for article in input {
            if let existing = byID[article.id], existing.publishedAt >= article.publishedAt { continue }
            byID[article.id] = article
        }
        let unique = byID.values.sorted { $0.publishedAt != $1.publishedAt ? $0.publishedAt > $1.publishedAt : $0.id < $1.id }
        return engine.distinct(unique).map { unique[$0] }
    }
}
