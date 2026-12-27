import Foundation

public struct TitleArchiveStatus: Sendable, Equatable {
    /// Stories known per outlet.
    public var counts: [NewsSource: Int] = [:]
    public var bytes = 0
    /// Parts of the archives read, of all there are.
    public var done = 0
    public var total = 0
    /// What is being read now ("Știrile ProTV, politic, pagina 420"), nil while nothing is.
    public var current: String?
    public var stories: Int { counts.values.reduce(0, +) }
    public init() {}
}

/// Every headline the outlets ever published, as far as their own lists and the Wayback Machine go,
/// gathered once and then searched on this Mac without asking any site.
///
/// Per story only its address, its date and its headline are kept (some 200 bytes); where the
/// headline is just the address with spaces, not even that. Știrile ProTV comes first, then the
/// other outlets. The reading is slow and continues where it stopped (`TitleArchive+Reading`).
/// The archive has its own file, which the cache cleanup never touches.
public actor TitleArchive {
    /// One story as a list names it.
    struct Story: Sendable, Equatable {
        var url: URL
        /// nil when the list holds only addresses.
        var title: String?
        var published: Date
        var precision: DatePrecision
    }

    static let sources: [NewsSource] = [.protv, .digi24, .observator, .kanald, .hotnews, .agerpres]

    private let database: SQLiteDatabase
    let client: any HTTPFetching
    let wayback: @Sendable (URL) async throws -> Data
    /// The most of one processor core the gathering may take, on average.
    let effort: Double
    var status = TitleArchiveStatus()
    /// An outlet that refused or did not answer is left alone until then.
    var pausedUntil: [String: Date] = [:]

    public init(fileURL: URL, client: any HTTPFetching, wayback: (@Sendable (URL) async throws -> Data)? = nil, effort: Double = 0.1) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        database = try SQLiteDatabase(path: fileURL.path(percentEncoded: false))
        self.client = client
        self.effort = effort
        let slow = HTTPClient(timeout: 90)
        self.wayback = wayback ?? { try await slow.getData($0, headers: ["User-Agent": WaybackCatalog.userAgent]) }
        try database.execute("""
            CREATE TABLE IF NOT EXISTS stories (id INTEGER PRIMARY KEY, key INTEGER NOT NULL, source INTEGER NOT NULL,
                published INTEGER NOT NULL, precise INTEGER NOT NULL, address TEXT NOT NULL, title TEXT NOT NULL)
            """)
        try database.execute("CREATE UNIQUE INDEX IF NOT EXISTS stories_key ON stories (key)")
        // Only the words' places are kept, not a second copy of the text.
        try database.execute("CREATE VIRTUAL TABLE IF NOT EXISTS words USING fts5(text, content='', detail=none, columnsize=0)")
        try database.execute("CREATE TABLE IF NOT EXISTS progress (key TEXT PRIMARY KEY, value TEXT NOT NULL, at REAL NOT NULL) WITHOUT ROWID")
        try Self.recheckKanalD(database)
    }

    /// Kanal D's stories were once dated by their last edit (`KanalDDates`): those dates are set
    /// aside and its few files are read again. Done once.
    private static func recheckKanalD(_ database: SQLiteDatabase) throws {
        let done = try database.query("SELECT 1 FROM progress WHERE key = 'kanald-dates'") { $0.double(0) }
        guard done.isEmpty, let number = sources.firstIndex(of: .kanald) else { return }
        try database.transaction {
            try database.execute("UPDATE stories SET precise = 0 WHERE source = ? AND precise = 1", [.integer(Int64(number))])
            try database.execute("DELETE FROM progress WHERE key LIKE 'sitemap-kanald-%'")
            try database.execute("INSERT INTO progress (key, value, at) VALUES ('kanald-dates', '1', 0)")
        }
    }

    // MARK: Search

    /// Stories whose headline or address holds every word (each as the start of a word), newest first.
    public func search(_ query: SearchQuery, limit: Int = 500) -> [Article] {
        let words = SearchMatcher.terms(query.trimmed)
        guard !words.isEmpty else { return [] }
        var condition = "id IN (SELECT rowid FROM words WHERE words MATCH ?)"
        var values: [SQLiteDatabase.Value] = [.text(words.map { "\"\($0)\"*" }.joined(separator: " AND "))]
        if !query.sources.isEmpty {
            let numbers = Self.sources.indices.filter { query.sources.contains(Self.sources[$0]) }
            guard !numbers.isEmpty else { return [] }
            condition += " AND source IN (\(numbers.map(String.init).joined(separator: ",")))"
        }
        // A story without a sure date stays in: its own page decides.
        if let start = query.period.start {
            condition += " AND (precise = 0 OR published >= ?)"
            values.append(.integer(Int64(start.timeIntervalSince1970)))
        }
        if let end = query.period.end {
            condition += " AND published < ?"
            values.append(.integer(Int64(end.timeIntervalSince1970)))
        }
        let rows = try? database.query("SELECT source, published, precise, address, title FROM stories WHERE \(condition) ORDER BY published DESC LIMIT \(limit)", values) { row -> Article? in
            guard let source = Self.sources[safe: Int(row.double(0))], let address = row.text(3),
                  let url = URL(string: address.hasPrefix("/") ? Self.base(source) + address : address), !DateArchiveProvider.isDigi24Show(url) else { return nil }
            let title = row.text(4).flatMap { $0.isEmpty ? nil : $0 } ?? SitemapParser.title(fromSlug: url)
            return ArticleListingParser.article(url: url, title: title, summary: "", imageURL: nil,
                                                published: Date(timeIntervalSince1970: row.double(1)), author: nil, source: source,
                                                precision: [.unknown, .day, .minute][safe: Int(row.double(2))] ?? .unknown)
        }
        return rows ?? []
    }

    public func currentStatus() -> TitleArchiveStatus {
        var result = status
        let rows = (try? database.query("SELECT source, count(*) FROM stories GROUP BY source") { (Int($0.double(0)), Int($0.double(1))) }) ?? []
        for (number, count) in rows { if let source = Self.sources[safe: number] { result.counts[source] = count } }
        result.bytes = database.integer("PRAGMA page_count") * database.integer("PRAGMA page_size")
        return result
    }

    public func delete() {
        try? database.execute("DELETE FROM stories")
        try? database.execute("INSERT INTO words (words) VALUES ('delete-all')")
        try? database.execute("DELETE FROM progress")
        try? database.execute("VACUUM")
        try? database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        status = TitleArchiveStatus()
        pausedUntil = [:]
    }

    // MARK: Writing

    /// Adds the stories not known yet; a real headline or a surer date replaces what an address gave.
    /// The progress is written together with them, so nothing is lost or read twice.
    @discardableResult
    func add(_ stories: [Story], source: NewsSource, progress: (key: String, value: String)? = nil, now: Date = .now) -> Int {
        guard let number = Self.sources.firstIndex(of: source) else { return 0 }
        var added = 0
        let site = Self.site(source)
        try? database.transaction {
            for story in stories {
                let canonical = URLCanonicalizer.canonical(story.url)
                let key = SQLiteDatabase.Value.integer(Self.hash(canonical))
                let fromAddress = SitemapParser.title(fromSlug: story.url)
                let title = story.title.flatMap { $0 == fromAddress ? nil : $0 } ?? ""
                let precise: Int64 = switch story.precision {
                case .unknown: 0
                case .day: 1
                default: 2
                }
                let address = canonical.hasPrefix(site + "/") ? String(canonical.dropFirst(site.count)) : canonical
                try database.execute("INSERT OR IGNORE INTO stories (key, source, published, precise, address, title) VALUES (?, ?, ?, ?, ?, ?)",
                                     [key, .integer(Int64(number)), .integer(Int64(story.published.timeIntervalSince1970)), .integer(precise), .text(address), .text(title)])
                if database.changes() > 0 {
                    added += 1
                    try database.execute("INSERT INTO words (rowid, text) SELECT id, ? FROM stories WHERE key = ?",
                                         [.text(RomanianText.normalize(title + " " + fromAddress)), key])
                } else {
                    if !title.isEmpty { try database.execute("UPDATE stories SET title = ? WHERE key = ? AND title = ''", [.text(title), key]) }
                    if precise > 0 {
                        try database.execute("UPDATE stories SET published = ?, precise = ? WHERE key = ? AND precise < ?",
                                             [.integer(Int64(story.published.timeIntervalSince1970)), .integer(precise), key, .integer(precise)])
                    }
                }
            }
            if let progress {
                try database.execute("INSERT OR REPLACE INTO progress (key, value, at) VALUES (?, ?, ?)",
                                     [.text(progress.key), .text(progress.value), .double(now.timeIntervalSince1970)])
            }
        }
        return added
    }

    /// `add` a thousand at a time with rests between, so that a file of 40,000 stories neither holds a
    /// processor core nor keeps a search waiting. False when cancelled: the progress is not written then.
    func addGently(_ stories: [Story], source: NewsSource, progress: (key: String, value: String)) async -> Bool {
        var start = 0
        repeat {
            guard !Task.isCancelled else { return false }
            let end = min(start + 1000, stories.count)
            let began = ContinuousClock.now
            withPool { _ = add(Array(stories[start..<end]), source: source, progress: end == stories.count ? progress : nil) }
            start = end
            await rest(after: .now - began)
        } while start < stories.count
        return true
    }

    /// Work that took `time` is followed by a rest long enough to stay within `effort`.
    func rest(after time: Duration) async {
        guard effort < 1 else { return }
        try? await Task.sleep(for: min(time * (1 / effort - 1), .seconds(60)))
    }

    /// What Foundation leaves for later is freed at once.
    private func withPool(_ body: () -> Void) {
        #if canImport(ObjectiveC)
        autoreleasepool(invoking: body)
        #else
        body()
        #endif
    }

    func progress(_ key: String) -> (value: String, at: Date)? {
        (try? database.query("SELECT value, at FROM progress WHERE key = ?", [.text(key)]) { row in
            row.text(0).map { ($0, Date(timeIntervalSince1970: row.double(1))) }
        })?.first
    }

    /// The part of an address every story of the outlet shares.
    private static func site(_ source: NewsSource) -> String {
        let canonical = URLCanonicalizer.canonical(source.homepageURL)
        return canonical.hasSuffix("/") ? String(canonical.dropLast()) : canonical
    }

    /// The same with the outlet's own host ("www." included), for opening.
    private static func base(_ source: NewsSource) -> String {
        "https://" + (source.homepageURL.host() ?? "")
    }

    /// FNV-1a: stable across launches, unlike Hasher.
    static func hash(_ text: String) -> Int64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return Int64(bitPattern: hash)
    }
}
