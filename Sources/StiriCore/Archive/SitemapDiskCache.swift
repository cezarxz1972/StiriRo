import Foundation

/// Outlet sitemaps kept on disk in a compact form, so searching ten years of headlines downloads
/// each month once.
///
/// - One small file per sitemap: a header (`ETag`, `Last-Modified`, when it was read), then one
///   line per article: seconds, address, headline when the sitemap has one. Compressed on macOS.
/// - A closed month or year does not change: it is asked again only after `closedTTL`, with its
///   validators (a 304 costs nothing). The current one is asked again after `openTTL`.
/// - The folder is capped (`maxBytes`), the least recently used files go first. It lives in the
///   app's Caches folder and is emptied together with the other caches.
/// - Nothing is kept in memory between searches: a file is read, matched line by line, dropped.
public actor SitemapDiskCache {
    public static let defaultMaxBytes = 12 * 1024 * 1024
    static let openTTL: TimeInterval = 3600
    static let closedTTL: TimeInterval = 30 * 24 * 3600
    private static let formatLine = "stiri-sitemap 1"

    /// ~/Library/Caches/StiriRO/Sitemaps
    public static func defaultDirectory() -> URL {
        URL.cachesDirectory.appending(path: "StiriRO/Sitemaps", directoryHint: .isDirectory)
    }

    private let directory: URL?
    private let client: any HTTPFetching
    private let maxBytes: Int

    /// - Parameter directory: nil keeps nothing on disk (tests, no Caches folder).
    public init(directory: URL?, client: any HTTPFetching = HTTPClient(timeout: 20), maxBytes: Int = defaultMaxBytes) {
        self.directory = directory
        self.client = client
        self.maxBytes = maxBytes
        if let directory { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    }

    /// The entries of a sitemap that satisfy `wanted`, nil when it could not be read.
    /// - Parameter closedSince: when the period it covers ended (it no longer grows), nil while it
    ///   still does.
    public func entries(_ url: URL, closedSince: Date?, now: Date = .now,
                        where wanted: @Sendable @escaping (SitemapEntry) -> Bool = { _ in true }) async -> [SitemapEntry]? {
        let file = directory?.appending(path: Self.fileName(url))
        let client = client
        let result = await Self.load(url, file: file, closedSince: closedSince, client: client, now: now, where: wanted)
        if result?.written == true { trim() }
        return result?.entries
    }

    /// Off the actor, so several months are read side by side.
    @concurrent private nonisolated static func load(_ url: URL, file: URL?, closedSince: Date?, client: any HTTPFetching, now: Date,
                                                     where wanted: @Sendable (SitemapEntry) -> Bool) async -> (entries: [SitemapEntry], written: Bool)? {
        let stored = file.flatMap(read)
        // A copy taken before the period was over (plus a day of late edits) is still an open one.
        let isFinal = if let stored, let closedSince { stored.readAt > closedSince.addingTimeInterval(24 * 3600) } else { false }
        if let stored, abs(now.timeIntervalSince(stored.readAt)) < (isFinal ? closedTTL : openTTL) {
            if let file { touch(file) }
            return (decode(stored.body, where: wanted), false)
        }
        guard !Task.isCancelled else { return nil }
        guard let response = try? await client.get(url, validators: stored?.validators, policy: .standard) else {
            // Offline or refused: an older copy still answers for the past.
            return stored.map { (decode($0.body, where: wanted), false) }
        }
        switch response {
        case .notModified:
            guard let stored else { return nil }
            if let file { write(stored.body, validators: stored.validators, readAt: now, to: file) }
            return (decode(stored.body, where: wanted), false)
        case .data(var data, let validators):
            if Gzip.isGzip(data) {
                guard let inflated = Gzip.decompress(data) else { return nil }
                data = inflated
            }
            let entries = SitemapParser.entries(data, of: url)
            guard !entries.isEmpty else { return nil }
            if let file { write(encode(entries), validators: validators, readAt: now, to: file) }
            return (entries.filter(wanted), file != nil)
        }
    }

    // MARK: File format

    private struct Stored {
        var validators: HTTPValidators
        var readAt: Date
        var body: Substring
    }

    static func fileName(_ url: URL) -> String {
        // FNV-1a: stable across launches, unlike Hasher.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        // Files kept before Kanal D's dates were checked are not read again.
        let name = KanalDDates.isListed(url) ? url.absoluteString + "#2" : url.absoluteString
        for byte in name.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return String(hash, radix: 16) + ".sitemap"
    }

    static func encode(_ entries: [SitemapEntry]) -> Substring {
        var text = ""
        text.reserveCapacity(entries.count * 110)
        for entry in entries {
            let title = entry.title?.replacing(/[\t\n\r]+/, with: " ") ?? ""
            text += "\(entry.date.map { String(Int($0.timeIntervalSince1970)) } ?? "")\t\(entry.url.absoluteString)\t\(title)\n"
        }
        return text[...]
    }

    static func decode(_ body: Substring, where wanted: (SitemapEntry) -> Bool) -> [SitemapEntry] {
        var result: [SitemapEntry] = []
        for line in body.split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3, let url = URL(string: String(fields[1])) else { continue }
            let entry = SitemapEntry(url: url, date: Int(fields[0]).map { Date(timeIntervalSince1970: TimeInterval($0)) },
                                     title: fields[2].isEmpty ? nil : String(fields[2]), imageURL: nil)
            if wanted(entry) { result.append(entry) }
        }
        return result
    }

    private static func read(_ file: URL) -> Stored? {
        guard var data = try? Data(contentsOf: file) else { return nil }
        #if canImport(Darwin)
        guard let plain = try? (data as NSData).decompressed(using: .lzfse) as Data else { return nil }
        data = plain
        #endif
        let text = String(decoding: data, as: UTF8.self)
        let parts = text.split(separator: "\n", maxSplits: 4, omittingEmptySubsequences: false)
        guard parts.count == 5, parts[0] == formatLine, let seconds = TimeInterval(parts[1]) else { return nil }
        return Stored(validators: HTTPValidators(etag: parts[2].isEmpty ? nil : String(parts[2]),
                                                 lastModified: parts[3].isEmpty ? nil : String(parts[3])),
                      readAt: Date(timeIntervalSince1970: seconds), body: parts[4])
    }

    private static func write(_ body: Substring, validators: HTTPValidators, readAt: Date, to file: URL) {
        let text = [formatLine, String(readAt.timeIntervalSince1970), validators.etag ?? "", validators.lastModified ?? "", String(body)]
            .joined(separator: "\n")
        var data = Data(text.utf8)
        #if canImport(Darwin)
        guard let packed = try? (data as NSData).compressed(using: .lzfse) as Data else { return }
        data = packed
        #endif
        try? data.write(to: file, options: .atomic)
    }

    private static func touch(_ file: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: file.path(percentEncoded: false))
    }

    // MARK: Size

    public func usedBytes() -> Int { files().reduce(0) { $0 + $1.size } }

    private func files() -> [(url: URL, size: Int, used: Date)] {
        guard let directory,
              let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
        else { return [] }
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
    }

    private func trim() {
        var all = files()
        var total = all.reduce(0) { $0 + $1.size }
        guard total > maxBytes else { return }
        all.sort { $0.used < $1.used }
        for file in all where total > maxBytes * 9 / 10 {
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
        }
    }

    public func removeAll() {
        for file in files() { try? FileManager.default.removeItem(at: file.url) }
    }
}
