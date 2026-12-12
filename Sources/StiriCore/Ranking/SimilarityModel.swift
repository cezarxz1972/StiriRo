import Foundation

/// IDF-weighted similarity between article fingerprints.
///
/// Rare words ("Baric", "explozie", "Meloni") weigh far more than words that appear in
/// many headlines, so two outlets covering the same event score high even when their
/// wording differs.
struct SimilarityModel: Sendable {
    private let idf: [String: Double]
    private let defaultIDF: Double

    init(fingerprints: [TextFingerprint]) {
        var df: [String: Int] = [:]
        for fingerprint in fingerprints {
            for token in fingerprint.full {
                df[token, default: 0] += 1
            }
        }
        let n = Double(max(fingerprints.count, 1))
        var idf: [String: Double] = [:]
        idf.reserveCapacity(df.count)
        for (token, count) in df {
            idf[token] = log((n + 1) / (Double(count) + 0.5))
        }
        self.idf = idf
        self.defaultIDF = log(n + 1)
    }

    func weight(_ token: String) -> Double {
        idf[token] ?? defaultIDF
    }

    func weight(of set: Set<String>) -> Double {
        set.reduce(0) { $0 + weight($1) }
    }

    /// Weighted overlap coefficient on titles blended with weighted Jaccard on title + lead.
    func similarity(_ a: TextFingerprint, _ b: TextFingerprint) -> Double {
        let titleShared = weight(of: a.title.intersection(b.title))
        let titleMin = min(weight(of: a.title), weight(of: b.title))
        let titleScore = titleMin > 0 ? titleShared / titleMin : 0

        let fullShared = weight(of: a.full.intersection(b.full))
        let fullUnion = weight(of: a.full.union(b.full))
        let fullScore = fullUnion > 0 ? fullShared / fullUnion : 0

        return 0.55 * titleScore + 0.45 * min(1, fullScore * 2)
    }

    /// Plain title similarity for same-source duplicate detection.
    func titleSimilarity(_ a: TextFingerprint, _ b: TextFingerprint) -> Double {
        let shared = weight(of: a.title.intersection(b.title))
        let union = weight(of: a.title.union(b.title))
        return union > 0 ? shared / union : 0
    }
}
