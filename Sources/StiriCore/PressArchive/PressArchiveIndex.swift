import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Address and key of the person's own Turso database. They are typed in the app and stay on this Mac,
/// never in the code, the preferences or a backup.
public struct PressArchiveKey: Codable, Equatable, Sendable {
    let address: URL
    let token: String

    /// nil when the address is not a Turso one (`libsql://…` or `https://…`) or a field is empty.
    public init?(address: String, token: String) {
        var address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.hasPrefix("libsql://") { address = "https://" + address.dropFirst(9) }
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        // Plain http would send the key in the open.
        guard let url = URL(string: address), url.scheme == "https", let host = url.host(), host.contains("."),
              let root = URL(string: "https://\(host)"), !token.isEmpty, !token.contains(where: \.isWhitespace) else { return nil }
        self.address = root
        self.token = token
    }
}

/// Keeps the key in a file only this user can read. Not in the Keychain: the app is signed anew at every
/// build, so macOS would ask for the login password after each update.
public struct PressArchiveKeyFile: Sendable {
    let url: URL

    #if canImport(Darwin)
    public static let standard = PressArchiveKeyFile(url: URL.applicationSupportDirectory.appending(path: "StiriRO/press-archive-key.json"))
    #endif

    func load() -> PressArchiveKey? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(PressArchiveKey.self, from: $0) }
    }

    func save(_ key: PressArchiveKey) throws {
        let data = try JSONEncoder().encode(key)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? remove()
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    func remove() throws {
        if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { try FileManager.default.removeItem(at: url) }
    }
}

/// The index gathered by `web/scripts/archive-indexer`: stories of outlets without a public search.
/// Only reads; the same table and question as `web/lib/turso.js`.
struct PressArchiveIndex: Sendable {
    typealias Send = @Sendable (URLRequest) async throws -> (Data, Int)

    enum Failure: LocalizedError, Equatable {
        case refusedKey, noArchive, unavailable(Int)

        var errorDescription: String? {
            switch self {
            case .refusedKey: "Turso nu acceptă cheia. Verifică dacă ai copiat-o întreagă."
            case .noArchive: "La această adresă nu e arhiva. Verifică dacă ai copiat-o întreagă."
            case .unavailable(let status): "Turso nu răspunde acum (\(status)). Încearcă mai târziu."
            }
        }
    }

    static let timeLimit: Duration = .seconds(20)
    private static let session = URLSession(configuration: .ephemeral)

    let key: PressArchiveKey
    private let send: Send

    init(key: PressArchiveKey, send: @escaping Send = { request in
        let (data, response) = try await PressArchiveIndex.session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }) {
        self.key = key
        self.send = send
    }

    /// Throws when the address or the key is wrong.
    func check() async throws {
        _ = try await rows("SELECT id FROM articles_archive LIMIT 1", [])
    }

    func page(_ page: Int, for query: PressArchiveQuery) async throws -> PressArchiveService.Page {
        let size = PressArchiveService.pageSize
        // Ranks first and reads the 50 stories after: joined in one step, a common word made Turso read the
        // whole text of every story that holds it. The "+" keeps SQLite from searching once for each day's story.
        var days = "", args = [Self.match(query)]
        if query.from > PressArchiveQuery.firstDay || query.to < PressArchiveQuery.lastDay {
            days = """
                AND +rowid IN (SELECT id FROM articles_archive WHERE year BETWEEN \(query.from.year) AND \(query.to.year)
                               AND published_at >= ? AND published_at < ?)
                """
            args += [query.from.start.ISO8601Format(), query.to.adding(days: 1).start.ISO8601Format()]
        }
        let found = try await rows("""
            SELECT a.url, a.source_id, a.source_name, a.title, a.snippet, a.author, a.published_at
            FROM (SELECT rowid AS id, bm25(articles_archive_fts, 4.0, 1.0) AS score FROM articles_archive_fts
                  WHERE articles_archive_fts MATCH ? \(days)
                  ORDER BY score, rowid LIMIT \(size + 1) OFFSET \((page - 1) * size)) f
            JOIN articles_archive a ON a.id = f.id ORDER BY f.score, f.id
            """, args)
        return PressArchiveService.Page(stories: found.prefix(size).compactMap(Self.story), hasMore: found.count > size && page < PressArchiveService.lastPage)
    }

    /// The rules of `PressArchiveQuery.matches`; quotes keep words like "OR" from being read as commands.
    static func match(_ query: PressArchiveQuery) -> String {
        (query.phrases.map { "\"\($0)\"" } + query.words.map { PressArchiveQuery.isWhole($0) ? "\"\($0)\"" : "\"\($0)\"*" }).joined(separator: " ")
    }

    private static func story(_ row: [String: String]) -> PressArchiveStory? {
        guard var link = row["url"], let title = row["title"], !title.isEmpty, let day = row["published_at"],
              let published = RomanianDateParser.date(from: day) else { return nil }
        // The system refuses plain http.
        if link.hasPrefix("http://") { link = "https://" + link.dropFirst(7) }
        guard let url = URL(string: link), url.scheme == "https", let host = url.host() else { return nil }
        let id = row["source_id"] ?? host, author = row["author"] ?? ""
        let outlet = PressArchiveOutlet.all.first { $0.id == id }
            ?? PressArchiveOutlet(id: id, name: row["source_name"] ?? host, host: "", start: PressArchiveQuery.firstDay, ignoresQuotes: false)
        var article = Article(id: ExternalURL.articleID(for: url), source: NewsSource(articleURL: url) ?? .external(domain: host), title: title,
                              summary: row["snippet"] ?? "", url: url, imageURL: nil, publishedAt: published, category: .divers, rawCategory: nil,
                              isNoise: false, author: author.isEmpty ? nil : author)
        // The indexer writes noon UTC when the page gives only the day.
        article.datePrecision = day.hasSuffix("T12:00:00Z") ? .day : .minute
        return PressArchiveStory(article: article, outlet: outlet)
    }

    // MARK: Turso's HTTP API (Hrana 2)

    private struct Answer: Decodable {
        struct Entry: Decodable { let type: String; let response: Response?; let error: Problem? }
        struct Problem: Decodable { let message: String }
        struct Response: Decodable { let result: Table? }
        struct Table: Decodable { let cols: [Column]; let rows: [[Cell]] }
        struct Column: Decodable { let name: String? }
        struct Cell: Decodable {
            let text: String?

            enum CodingKeys: CodingKey { case type, value }
            init(from decoder: any Decoder) throws {
                let cell = try decoder.container(keyedBy: CodingKeys.self)
                // Integers come as text too; no other kind is asked for.
                text = try? cell.decode(String.self, forKey: .value)
            }
        }
        let results: [Entry]
    }

    private func rows(_ sql: String, _ args: [String]) async throws -> [[String: String]] {
        var request = URLRequest(url: key.address.appending(path: "v2/pipeline"), timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key.token)", forHTTPHeaderField: "Authorization")
        let statement: [String: Any] = ["sql": sql, "args": args.map { ["type": "text", "value": $0] }]
        request.httpBody = try JSONSerialization.data(withJSONObject: ["requests": [["type": "execute", "stmt": statement], ["type": "close"]]])
        let (data, status) = try await Deadline.run(Self.timeLimit) { [send, request] in try await send(request) }
        switch status {
        case 200: break
        case 401, 403: throw Failure.refusedKey
        case 404: throw Failure.noArchive
        default: throw Failure.unavailable(status)
        }
        guard let entry = try JSONDecoder().decode(Answer.self, from: data).results.first else { throw URLError(.cannotParseResponse) }
        guard let table = entry.response?.result else {
            throw entry.error?.message.contains("no such table") == true ? Failure.noArchive : Failure.unavailable(status)
        }
        return table.rows.map { row in
            Dictionary(zip(table.cols, row).compactMap { column, cell in column.name.flatMap { name in cell.text.map { (name, $0) } } }, uniquingKeysWith: { first, _ in first })
        }
    }
}
