import Foundation

/// Transparent components of a story's importance score.
public struct ScoreBreakdown: Hashable, Codable, Sendable {
    public var convergence: Double
    public var prominence: Double
    public var recency: Double
    public var noisePenalty: Double

    public init(convergence: Double = 0, prominence: Double = 0, recency: Double = 0, noisePenalty: Double = 0) {
        self.convergence = convergence
        self.prominence = prominence
        self.recency = recency
        self.noisePenalty = noisePenalty
    }

    public var total: Double { convergence + prominence + recency - noisePenalty }
}
