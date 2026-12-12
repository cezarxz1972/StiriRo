import Foundation

/// Scores story clusters: cross-source convergence, homepage prominence, recency decay
/// and an anti-noise penalty. Every component is kept in `ScoreBreakdown`.
public struct ImportanceScorer: Sendable {
    public let configuration: RankingConfiguration

    public init(configuration: RankingConfiguration = .default) {
        self.configuration = configuration
    }

    /// - Parameter homepageSlugs: per-source slugs in homepage order (index 0 = lead story).
    public func rank(
        clusters: [[Article]],
        homepageSlugs: [NewsSource: [String]],
        now: Date = .now
    ) -> [RankedStory] {
        let positions = homepageSlugs.mapValues { slugs in
            Dictionary(slugs.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        }

        return clusters.compactMap { cluster -> RankedStory? in
            guard !cluster.isEmpty else { return nil }
            let ranks: [(Article, Int)] = cluster.compactMap { article in
                positions[article.source]?[article.slug].map { (article, $0) }
            }
            let lead = chooseLead(cluster, ranks: ranks)
            let related = cluster
                .filter { $0.id != lead.id }
                .sorted { $0.publishedAt > $1.publishedAt }

            var breakdown = ScoreBreakdown()
            breakdown.convergence = convergence(cluster)
            breakdown.prominence = prominence(ranks)
            let newest = cluster.map(\.publishedAt).max() ?? lead.publishedAt
            let age = max(0, now.timeIntervalSince(newest))
            breakdown.recency = configuration.recencyMax * pow(0.5, age / configuration.recencyHalfLife)
            breakdown.noisePenalty = lead.isNoise ? configuration.noisePenalty : 0

            return RankedStory(
                lead: lead,
                related: related,
                breakdown: breakdown,
                homepageRank: ranks.map(\.1).min()
            )
        }
        .sorted { lhs, rhs in
            lhs.score != rhs.score ? lhs.score > rhs.score : lhs.lead.publishedAt > rhs.lead.publishedAt
        }
    }

    func convergence(_ cluster: [Article]) -> Double {
        let sources = Set(cluster.map(\.source)).count
        guard sources >= 2 else { return 0 }
        let base = configuration.convergenceTwoSources
            + Double(sources - 2) * configuration.convergencePerExtraSource
        let extraArticles = Double(cluster.count - sources) * configuration.convergencePerExtraArticle
        return base + min(extraArticles, configuration.convergenceExtraArticleCap)
    }

    func prominence(_ ranks: [(Article, Int)]) -> Double {
        // Best position per outlet.
        var best: [NewsSource: Int] = [:]
        for (article, rank) in ranks {
            best[article.source] = min(best[article.source] ?? .max, rank)
        }
        let scores = best.values
            .map { configuration.prominenceMax * exp(-Double($0) / configuration.prominenceDecay) }
            .sorted(by: >)
        guard let first = scores.first else { return 0 }
        let second = scores.dropFirst().first ?? 0
        return first + second * configuration.prominenceSecondSourceFactor
    }

    /// Prefers the most prominent homepage placement, then items with an image, then the newest.
    private func chooseLead(_ cluster: [Article], ranks: [(Article, Int)]) -> Article {
        if let top = ranks.min(by: { $0.1 < $1.1 })?.0, top.imageURL != nil {
            return top
        }
        return cluster.max { lhs, rhs in
            let lhsImage = lhs.imageURL != nil, rhsImage = rhs.imageURL != nil
            if lhsImage != rhsImage { return !lhsImage }
            return lhs.publishedAt < rhs.publishedAt
        } ?? cluster[0]
    }
}
