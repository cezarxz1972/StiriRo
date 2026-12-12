import Foundation

/// Deduplicates articles and groups cross-source coverage of the same event.
public struct StoryClusterer: Sendable {
    public let configuration: RankingConfiguration

    public init(configuration: RankingConfiguration = .default) {
        self.configuration = configuration
    }

    /// Returns clusters of articles; each inner array covers one story.
    public func cluster(_ input: [Article]) -> [[Article]] {
        let articles = deduplicate(input)
        guard !articles.isEmpty else { return [] }

        let fingerprints = articles.map(TextFingerprint.init)
        let model = SimilarityModel(fingerprints: fingerprints)
        // Sort indices by date so we only compare articles within the time window.
        let order = articles.indices.sorted { articles[$0].publishedAt < articles[$1].publishedAt }
        var sets = UnionFind(count: articles.count)

        for (position, i) in order.enumerated() {
            var next = position + 1
            while next < order.count {
                let j = order[next]
                let gap = articles[j].publishedAt.timeIntervalSince(articles[i].publishedAt)
                if gap > configuration.clusterWindow { break }
                if articles[i].source != articles[j].source,
                   !articles[i].isNoise, !articles[j].isNoise,
                   model.similarity(fingerprints[i], fingerprints[j]) >= configuration.clusterThreshold {
                    sets.union(i, j)
                }
                next += 1
            }
        }

        var groups: [Int: [Article]] = [:]
        for index in articles.indices {
            groups[sets.find(index), default: []].append(articles[index])
        }
        return Array(groups.values)
    }

    /// Removes same-URL items and near-identical headlines from the same outlet (keeps the newest).
    public func deduplicate(_ input: [Article]) -> [Article] {
        var byID: [String: Article] = [:]
        for article in input {
            if let existing = byID[article.id], existing.publishedAt >= article.publishedAt { continue }
            byID[article.id] = article
        }
        let unique = byID.values.sorted { $0.publishedAt > $1.publishedAt }
        let fingerprints = unique.map(TextFingerprint.init)
        let model = SimilarityModel(fingerprints: fingerprints)

        var kept: [Int] = []
        for index in unique.indices {
            let isDuplicate = kept.contains { keptIndex in
                unique[keptIndex].source == unique[index].source
                    && model.titleSimilarity(fingerprints[keptIndex], fingerprints[index]) >= configuration.duplicateThreshold
            }
            if !isDuplicate { kept.append(index) }
        }
        return kept.map { unique[$0] }
    }
}
