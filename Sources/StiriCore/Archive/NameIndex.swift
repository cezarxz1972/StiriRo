import Foundation

public struct NameIndexStatus: Sendable, Equatable {
    public var stories = 0
    public var bytes = 0
    /// The oldest story read so far.
    public var oldest: Date?
    public init() {}
}

/// A small index of who Știrile ProTV's stories talk about, built slowly while the app is open.
///
/// Each story's page is read once and only its link, headline, date, byline and the names written
/// in it are kept (some half a kilobyte), never its text. Newest months come first (sitemaps, from
/// 2017), then "Ultimele știri" back to 2008. It has its own file, which the cache cleanup never
/// touches; only the person deletes it.
public actor NameIndex {
    /// Left off the stored links: every one starts with it.
    private static let site = "https://stirileprotv.ro"
    private let database: SQLiteDatabase
    private let path: String
    private let client: any HTTPFetching

    public init(fileURL: URL, client: any HTTPFetching) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        path = fileURL.path(percentEncoded: false)
        database = try SQLiteDatabase(path: path)
        self.client = client
        try database.execute("""
            CREATE TABLE IF NOT EXISTS stories (url TEXT PRIMARY KEY, published REAL NOT NULL, title TEXT NOT NULL,
                author TEXT NOT NULL, words TEXT NOT NULL) WITHOUT ROWID
            """)
        try database.execute("CREATE INDEX IF NOT EXISTS stories_published ON stories (published)")
        try database.execute("CREATE TABLE IF NOT EXISTS progress (key TEXT PRIMARY KEY, value INTEGER NOT NULL)")
    }

    // MARK: Search

    /// Stories whose names or headline hold every word (each as the start of a word), newest first.
    public func search(_ text: String, limit: Int = 500) -> [Article] {
        let words = SearchMatcher.terms(text)
        guard !words.isEmpty else { return [] }
        let condition = words.map { _ in "words LIKE ?" }.joined(separator: " AND ")
        let rows = try? database.query("SELECT url, published, title, author FROM stories WHERE \(condition) ORDER BY published DESC LIMIT \(limit)",
                                       words.map { .text("% \($0)%") }) { row -> Article? in
            guard let address = row.text(0), let url = URL(string: address.hasPrefix("/") ? Self.site + address : address), let title = row.text(2), !title.isEmpty else { return nil }
            let published = row.double(1), author = row.text(3) ?? ""
            // 0: its page printed no date. Until 2011 pages only gave the day.
            let date = Date(timeIntervalSince1970: published)
            let precision: DatePrecision = published <= 0 ? .unknown : date < ProTVArchiveService.firstExactDay.start ? .day : .minute
            return ArticleListingParser.article(url: url, title: title, summary: "", imageURL: nil, published: date,
                                                author: author.isEmpty ? nil : author, source: .protv, precision: precision)
        }
        return rows ?? []
    }

    public func status() -> NameIndexStatus {
        var status = NameIndexStatus()
        status.stories = database.integer("SELECT count(*) FROM stories")
        status.bytes = database.integer("PRAGMA page_count") * database.integer("PRAGMA page_size")
        let oldest = database.integer("SELECT min(published) FROM stories WHERE published > 0")
        if oldest > 0 { status.oldest = Date(timeIntervalSince1970: TimeInterval(oldest)) }
        return status
    }

    public func delete() {
        try? database.execute("DELETE FROM stories")
        try? database.execute("DELETE FROM progress")
        try? database.execute("VACUUM")
        try? database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    // MARK: Building

    /// Reads pages one at a time until cancelled or everything is read.
    /// - Parameter mayRun: false while the Mac runs on its battery or is hot.
    public func build(mayRun: @Sendable () -> Bool) async {
        var failures = 0
        var month = CalendarDay(containing: .now)
        let first = ProTVArchiveService.firstSitemapMonth
        while month >= first, !Task.isCancelled {
            let key = "month-\(month.year)-\(month.month)"
            if value(key) == nil {
                let isCurrent = month.month == CalendarDay(containing: .now).month && month.year == CalendarDay(containing: .now).year
                guard let links = await monthLinks(month) else {
                    try? await Task.sleep(for: .seconds(600))
                    continue
                }
                await read(links, failures: &failures, mayRun: mayRun)
                guard !Task.isCancelled else { return }
                if !isCurrent { set(key, 1) }
            }
            month = CalendarDay(containing: month.start.addingTimeInterval(-86_400 * Double(month.day)))
        }
        // Before the sitemaps: the list of everything, from about where 2016 ends.
        var page = value(Self.listKey) ?? ProTVTimeline.estimate(before: first.start, now: .now)
        while !Task.isCancelled {
            guard let url = ProTVTimeline.url(page: page) else { return }
            let data: Data
            do {
                data = try await client.data(from: url)
            } catch HTTPClient.HTTPError.status(let code) where code == 404 || code == 410 {
                return   // Past July 2008.
            } catch {
                try? await Task.sleep(for: .seconds(900))
                continue
            }
            let cards = ProTVCards.articles(html: String(decoding: data, as: UTF8.self))
            guard !cards.isEmpty else { return }
            await read(cards.map(\.url), failures: &failures, mayRun: mayRun)
            guard !Task.isCancelled else { return }
            page += 1
            set(Self.listKey, page)
        }
    }

    private static let listKey = "ultimele-stiri"

    private func monthLinks(_ month: CalendarDay) async -> [URL]? {
        let period = ArchiveDateFilter.customRange(from: month, to: month)
        let volumes = ProTVArchiveService.sitemapVolumes(for: period, now: .now)
        var links: [URL] = []
        for url in volumes.flatMap(\.urls) {
            guard let data = try? await client.data(from: url) else { return nil }
            links += SitemapParser.entries(data).map(\.url)
        }
        return links.filter { DateArchiveProvider.isArticle($0, source: .protv) && !ProTVArchiveService.isForeign($0) }
    }

    private func read(_ links: [URL], failures: inout Int, mayRun: @Sendable () -> Bool) async {
        for url in links {
            guard !Task.isCancelled else { return }
            let key = Self.key(url)
            if database.integer("SELECT count(*) FROM stories WHERE url = ?", [.text(key)]) > 0 { continue }
            while !mayRun(), !Task.isCancelled { try? await Task.sleep(for: .seconds(60)) }
            guard !Task.isCancelled else { return }
            do {
                let data = try await client.data(from: url)
                add(html: String(decoding: data, as: UTF8.self), url: url)
                failures = 0
            } catch {
                // A few failures in a row are the network or the site asking for a pause.
                failures += 1
                if failures >= 3 { try? await Task.sleep(for: .seconds(1800)) }
            }
        }
    }

    func add(html: String, url: URL) {
        let metadata = PageMetadataParser.parse(html: html, url: url)
        let title = metadata.title ?? ""
        var text = [title, metadata.summary ?? ""]
        if let body = SignOff.articleBody(html) {
            text.append(body)
        } else {
            for match in MarkupScan.matches(of: /<p\b[^>]*>(.*?)<\/p>/.dotMatchesNewlines().ignoresCase(), startingWith: "<p", in: html, limit: 80) {
                text.append(HTMLText.plainText(String(match.output.1)))
            }
        }
        let author = metadata.author.flatMap { AuthorNormalizer.isDesk($0) ? nil : $0 } ?? ""
        let words = Self.words(names: Self.names(in: text.joined(separator: "\n")) + [author], title: title)
        try? database.execute("INSERT OR REPLACE INTO stories (url, published, title, author, words) VALUES (?, ?, ?, ?, ?)",
                              [.text(Self.key(url)), .double(metadata.publishedAt?.timeIntervalSince1970 ?? 0),
                               .text(title), .text(author), .text(words)])
    }

    private static func key(_ url: URL) -> String {
        let address = URLCanonicalizer.canonical(url)
        return address.hasPrefix(site + "/") ? String(address.dropFirst(site.count)) : address
    }

    /// Capitalised words as they are written inside a sentence ("Paula Herlo", "Iohannis"). A lone
    /// capital at the start of a sentence is only its first word.
    static func names(in text: String) -> [String] {
        let pattern = /\p{Lu}[\p{L}\-]+(?:[ ]\p{Lu}[\p{L}\-]+){0,3}/
        var found: [String] = []
        for match in text.matches(of: pattern) {
            let isMultiple = match.output.contains(" ")
            if !isMultiple {
                let before = text[..<match.range.lowerBound].last { !$0.isWhitespace && !"„”\"(–—-".contains($0) }
                if before == nil || ".!?:\n".contains(before!) { continue }
            }
            found.append(String(match.output))
        }
        return found
    }

    /// " paula herlo cosmin savu …": every word once, so `LIKE '% word%'` finds it.
    static func words(names: [String], title: String) -> String {
        var seen = Set<String>()
        let all = (names + [title]).flatMap { RomanianText.normalize($0).split(separator: " ") }.filter { $0.count > 2 && seen.insert(String($0)).inserted }
        return " " + all.joined(separator: " ")
    }

    private func value(_ key: String) -> Int? {
        (try? database.query("SELECT value FROM progress WHERE key = ?", [.text(key)]) { Int($0.double(0)) })?.first
    }

    private func set(_ key: String, _ value: Int) {
        try? database.execute("INSERT OR REPLACE INTO progress (key, value) VALUES (?, ?)", [.text(key), .double(Double(value))])
    }
}
