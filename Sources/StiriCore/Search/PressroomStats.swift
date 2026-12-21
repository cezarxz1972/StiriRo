import Foundation

/// „Statistici redacții": local, on-demand pressroom analytics over the search index.
public struct PressroomStats: Sendable, Equatable {
    public enum Period: String, CaseIterable, Sendable, Identifiable {
        case last7Days, last30Days, allTime
        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .last7Days: "Ultimele 7 zile"
            case .last30Days: "Ultimele 30 de zile"
            case .allTime: "Tot istoricul"
            }
        }

        /// Earliest publication time counted (nil = everything stored).
        public func start(now: Date) -> Date? {
            switch self {
            case .last7Days: now.addingTimeInterval(-7 * 24 * 3600)
            case .last30Days: now.addingTimeInterval(-30 * 24 * 3600)
            case .allTime: nil
            }
        }
    }

    /// „Scorul de viteză al redacțiilor" for one outlet.
    public struct SpeedScore: Sendable, Equatable, Identifiable {
        public var source: NewsSource
        /// Multi-source stories the outlet covered.
        public var stories = 0
        /// Stories it published first ("Primul").
        public var firsts = 0
        /// Minutes behind the first outlet, only for stories where it was not first.
        public var medianMinutesBehind: Double?
        public var averageMinutesBehind: Double?

        public var id: String { source.rawValue }
        /// Share of its stories where it was first (0…1).
        public var winRate: Double { stories == 0 ? 0 : Double(firsts) / Double(stories) }
    }

    public struct CategoryCount: Sendable, Equatable, Identifiable {
        public var category: NewsCategory
        public var count: Int
        public var id: String { category.rawValue }
    }

    public struct ReporterCount: Sendable, Equatable, Identifiable {
        public var name: String
        public var count: Int
        /// Outlet the reporter appears under most.
        public var source: NewsSource?
        public var id: String { RomanianText.normalize(name) }
    }

    public var period: Period
    public var computedAt: Date
    /// Articles counted in the period (all of the index, not just the speed sample).
    public var articleCount = 0
    /// Multi-source stories with verified times behind the speed score.
    public var storiesCompared = 0
    public var speed: [SpeedScore] = []
    public var categories: [CategoryCount] = []
    public var reporters: [ReporterCount] = []

    public init(period: Period, computedAt: Date) {
        self.period = period
        self.computedAt = computedAt
    }
}

/// Pure computations behind `PressroomStatsService` (testable without a database).
public enum PressroomStatsCalculator {
    /// A later copy more than this far behind is a follow-up, not the same race.
    public static let maxLag: TimeInterval = 12 * 3600

    /// Ranks outlets by how often they published a multi-source story first. Only stories whose
    /// copies all carry a real time (minute or better) count; ties at the same minute credit
    /// every outlet that shared it. Order: wins, then win rate, then median lag.
    public static func speedScores(clusters: [[Article]]) -> (scores: [PressroomStats.SpeedScore], compared: Int) {
        var scores: [NewsSource: PressroomStats.SpeedScore] = [:]
        var lags: [NewsSource: [Double]] = [:]
        var compared = 0
        for cluster in clusters {
            let timed = cluster.filter { $0.effectiveDatePrecision >= .minute && !$0.isNoise }
            // Earliest copy per outlet.
            var firstBySource: [NewsSource: Date] = [:]
            for article in timed {
                if let known = firstBySource[article.source], known <= article.publishedAt { continue }
                firstBySource[article.source] = article.publishedAt
            }
            guard firstBySource.count >= 2, let earliest = firstBySource.values.min() else { continue }
            compared += 1
            for (source, date) in firstBySource {
                var score = scores[source] ?? PressroomStats.SpeedScore(source: source)
                score.stories += 1
                let lag = date.timeIntervalSince(earliest)
                if lag < 60 {
                    score.firsts += 1
                } else if lag <= maxLag {
                    lags[source, default: []].append(lag / 60)
                }
                scores[source] = score
            }
        }
        let ranked = scores.values.map { score -> PressroomStats.SpeedScore in
            var score = score
            let values = (lags[score.source] ?? []).sorted()
            if !values.isEmpty {
                score.averageMinutesBehind = values.reduce(0, +) / Double(values.count)
                score.medianMinutesBehind = values.count % 2 == 1
                    ? values[values.count / 2] : (values[values.count / 2 - 1] + values[values.count / 2]) / 2
            }
            return score
        }.sorted { a, b in
            if a.firsts != b.firsts { return a.firsts > b.firsts }
            if a.winRate != b.winRate { return a.winRate > b.winRate }
            let am = a.medianMinutesBehind ?? .infinity, bm = b.medianMinutesBehind ?? .infinity
            if am != bm { return am < bm }
            return a.source.rawValue < b.source.rawValue
        }
        return (ranked, compared)
    }

    /// Every sidebar category (Sănătate and Educație included), in sidebar order, plus Diverse
    /// when anything landed there.
    public static func categories(_ counts: [NewsCategory: Int]) -> [PressroomStats.CategoryCount] {
        var result = NewsCategory.sidebarCategories.map { PressroomStats.CategoryCount(category: $0, count: counts[$0] ?? 0) }
        if let divers = counts[.divers], divers > 0 { result.append(PressroomStats.CategoryCount(category: .divers, count: divers)) }
        return result
    }

    /// Top reporters: real names only (no desks, initials or outlet names), merged across
    /// spelling variants that fold to the same name, most articles first.
    public static func reporters(_ rows: [(name: String, source: NewsSource?, count: Int)], limit: Int = 15)
        -> [PressroomStats.ReporterCount] {
        var merged: [String: PressroomStats.ReporterCount] = [:]
        var sourceCounts: [String: [NewsSource: Int]] = [:]
        var order: [String] = []
        for row in rows {
            for name in AuthorNormalizer.split(row.name) {
                guard let clean = AuthorNormalizer.normalize(name), !AuthorNormalizer.isDesk(clean),
                      !AuthorNormalizer.isInitials(clean), clean.split(separator: " ").count >= 2 else { continue }
                let key = RomanianText.normalize(clean)
                if merged[key] == nil {
                    order.append(key)
                    merged[key] = PressroomStats.ReporterCount(name: clean, count: 0)
                }
                merged[key]?.count += row.count
                // The spelling with diacritics wins ("Andreea Ștefan" over "Andreea Stefan").
                if let current = merged[key]?.name, clean.unicodeScalars.contains(where: { !$0.isASCII }),
                   !current.unicodeScalars.contains(where: { !$0.isASCII }) {
                    merged[key]?.name = clean
                }
                if let source = row.source { sourceCounts[key, default: [:]][source, default: 0] += row.count }
            }
        }
        return order.compactMap { key -> PressroomStats.ReporterCount? in
            guard var value = merged[key] else { return nil }
            value.source = sourceCounts[key]?.max { a, b in a.value != b.value ? a.value < b.value : a.key.rawValue > b.key.rawValue }?.key
            return value
        }
        .sorted { a, b in a.count != b.count ? a.count > b.count : a.name < b.name }
        .prefix(limit)
        .map { $0 }
    }
}

/// On-demand only: each call runs a few bounded SQLite queries and returns. No timers, no
/// background work, nothing cached between calls, so it costs zero CPU while the sheet is closed.
public actor PressroomStatsService {
    /// Most timed articles clustered for the speed score (newest first); keeps RAM and CPU bounded
    /// on "Tot istoricul".
    public static let speedSampleLimit = 4000

    private let store: ArticleStore

    public init(store: ArticleStore) {
        self.store = store
    }

    public func compute(period: PressroomStats.Period, now: Date = .now) async -> PressroomStats {
        let start = period.start(now: now)
        var stats = PressroomStats(period: period, computedAt: now)
        stats.articleCount = await store.statsArticleCount(since: start)
        stats.categories = PressroomStatsCalculator.categories(await store.statsCategoryCounts(since: start))
        stats.reporters = PressroomStatsCalculator.reporters(await store.statsAuthorCounts(since: start))
        let sample = await store.statsTimedArticles(since: start, limit: Self.speedSampleLimit)
        guard !Task.isCancelled else { return stats }
        let clusters = StoryClusterer().cluster(sample).filter { Set($0.map(\.source)).count >= 2 }
        let speed = PressroomStatsCalculator.speedScores(clusters: clusters)
        stats.speed = speed.scores
        stats.storiesCompared = speed.compared
        return stats
    }
}

extension ArticleStore {
    private func periodFilter(_ start: Date?) -> (String, [SQLiteDatabase.Value]) {
        guard let start else { return ("", []) }
        return ("WHERE published >= ?", [.double(start.timeIntervalSince1970)])
    }

    func statsArticleCount(since start: Date?) -> Int {
        let (filter, values) = periodFilter(start)
        return db.integer("SELECT count(*) FROM catalog \(filter)", values)
    }

    /// Category per article straight from the stored JSON (no decoding in Swift).
    func statsCategoryCounts(since start: Date?) -> [NewsCategory: Int] {
        let (filter, values) = periodFilter(start)
        let rows = (try? db.query(
            "SELECT json_extract(CAST(json AS TEXT), '$.category'), count(*) FROM catalog \(filter) GROUP BY 1", values
        ) { row -> (NewsCategory, Int) in
            (row.text(0).flatMap(NewsCategory.init(rawValue:)) ?? .divers, Int(row.double(1)))
        }) ?? []
        return Dictionary(rows, uniquingKeysWith: +)
    }

    /// Bylines with article counts (grouped by the folded name), at most 200 groups.
    func statsAuthorCounts(since start: Date?) -> [(name: String, source: NewsSource?, count: Int)] {
        let (filter, values) = periodFilter(start)
        let condition = filter.isEmpty ? "WHERE author_norm != ''" : "\(filter) AND author_norm != ''"
        return (try? db.query(
            """
            SELECT max(COALESCE(NULLIF(json_extract(CAST(json AS TEXT), '$.author'), ''),
                                (SELECT author FROM authors a WHERE a.id = catalog.id), '')), outlet, count(*) AS n
            FROM catalog \(condition) GROUP BY author_norm, outlet ORDER BY n DESC LIMIT 200
            """,
            values
        ) { row -> (name: String, source: NewsSource?, count: Int)? in
            guard let name = row.text(0), !name.isEmpty else { return nil }
            return (name, row.text(1).flatMap(NewsSource.init(rawValue:)), Int(row.double(2)))
        }) ?? []
    }

    /// Newest articles of the period with a known publication time, for the speed score.
    func statsTimedArticles(since start: Date?, limit: Int) -> [Article] {
        let (filter, values) = periodFilter(start)
        let decoder = decoder
        let rows = (try? db.query(
            "SELECT json FROM catalog \(filter) ORDER BY published DESC LIMIT ?", values + [.double(Double(limit))]
        ) { row in row.blob(0).flatMap { try? decoder.decode(Article.self, from: $0) } }) ?? []
        return rows.filter { $0.effectiveDatePrecision >= .minute }
    }
}
