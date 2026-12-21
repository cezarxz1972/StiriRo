import Foundation

/// Tunable weights of the importance engine. Defaults are calibrated on live feeds.
public struct RankingConfiguration: Sendable, Hashable {
    /// Two articles cluster only if published within this window. Beyond 12 h they must be more alike,
    /// beyond 18 h much more (`EditorialClusterEngine.requiredScore`).
    public var clusterWindow: TimeInterval = 36 * 3600
    /// Minimum similarity for cross-source clustering.
    public var clusterThreshold: Double = 0.30
    /// Minimum title similarity to treat two same-source items as duplicates.
    public var duplicateThreshold: Double = 0.80

    /// Score for a story covered by 2 outlets; each further outlet adds `convergencePerExtraSource`.
    public var convergenceTwoSources: Double = 4.0
    public var convergencePerExtraSource: Double = 2.0
    /// Small bonus for each extra article in the cluster beyond one per outlet (capped).
    public var convergencePerExtraArticle: Double = 0.3
    public var convergenceExtraArticleCap: Double = 1.0

    /// Score for the lead (hero) slot on a homepage, decaying with position.
    public var prominenceMax: Double = 3.0
    public var prominenceDecay: Double = 6.0
    /// Fraction of the second outlet's prominence that is added.
    public var prominenceSecondSourceFactor: Double = 0.5

    /// Recency score for a brand new story, halving every `recencyHalfLife`.
    public var recencyMax: Double = 4.0
    public var recencyHalfLife: TimeInterval = 6 * 3600

    public var noisePenalty: Double = 8.0

    public init() {}

    public static let `default` = RankingConfiguration()
}
