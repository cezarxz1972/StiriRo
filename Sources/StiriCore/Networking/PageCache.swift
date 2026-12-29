import Foundation

/// The lists of an archive already read: author, topic, section and "Ultimele știri" pages of
/// stirileprotv.ro, and the Wayback Machine's lists. Going from 2025 to 2024 and back, or asking for
/// the same reporter again, takes them from here instead of from the site.
///
/// - The first page of a list changes with every story and is good for ten minutes; the ones after
///   it for a day, those of "Ultimele știri", which move with every story published, for half an
///   hour. That a page does not exist is remembered too.
/// - An older copy still answers when the site cannot be asked: a pause, no connection.
/// - The same page is asked for once, however many want it at the same time.
/// - Files live in Caches/StiriRO/Pages, a few megabytes, the least recently used go first. Nothing
///   is kept in memory.
///
/// Stories, the news feed and pictures pass through untouched.
public actor PageCache: HTTPFetching {
    public static let defaultMaxBytes = 8 * 1024 * 1024
    /// A copy older than this no longer stands in for the page.
    static let longestUse: TimeInterval = 30 * 24 * 3600
    private static let formatLine = "stiri-page 1"

    /// ~/Library/Caches/StiriRO/Pages
    public static func defaultDirectory() -> URL {
        URL.cachesDirectory.appending(path: "StiriRO/Pages", directoryHint: .isDirectory)
    }

    private let client: any HTTPFetching
    private let directory: URL?
    private let maxBytes: Int
    private let flights = SingleFlight<URL, HTTPClient.Response>()

    /// - Parameter directory: nil keeps nothing, and only shares requests under way.
    public init(client: any HTTPFetching, directory: URL?, maxBytes: Int = defaultMaxBytes) {
        self.client = client
        self.directory = directory
        self.maxBytes = maxBytes
        if let directory { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    }

    // MARK: How long a page is good for

    struct Life: Sendable, Equatable {
        var page: TimeInterval
        /// "There is no such page" (404, 410).
        var missing: TimeInterval
    }

    /// nil for what is not a list.
    static func life(of url: URL) -> Life? {
        let minute: TimeInterval = 60, day: TimeInterval = 24 * 3600
        let path = url.path()
        if url.host() == "web.archive.org" {
            if path.hasPrefix("/cdx/") { return Life(page: 7 * day, missing: day) }
            // A saved copy never changes.
            return path.hasPrefix("/web/") ? Life(page: longestUse, missing: 7 * day) : nil
        }
        let isTimeline = path.hasPrefix("/\(ProTVTimeline.path)")
        guard ProTVEndpointClass.isCounted(url), ProTVEndpointClass.classify(url) == .htmlSearchAndArchive || isTimeline else { return nil }
        if ProTVEndpointClass.page(of: url) <= 1 { return Life(page: 10 * minute, missing: 7 * day) }
        return Life(page: isTimeline ? 30 * minute : day, missing: day)
    }

    // MARK: HTTPFetching

    public func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
        let client = client
        return try await page(url, isForced: policy == .forceRefresh) { try await client.get(url, validators: validators, policy: policy) }
    }

    public func get(_ url: URL, within limit: Duration) async throws -> HTTPClient.Response {
        let client = client
        return try await page(url, isForced: false) { try await client.get(url, within: limit) }
    }

    public func prefix(_ url: URL, maxBytes: Int) async throws -> Data { try await client.prefix(url, maxBytes: maxBytes) }
    public func expectedWait(for url: URL) async -> TimeInterval { await client.expectedWait(for: url) }
    public func refusal(for url: URL) async -> String? { await client.refusal(for: url) }

    /// The page from its copy, or from the site and then kept.
    func page(_ url: URL, isForced: Bool, now: Date = .now, _ request: @escaping @Sendable () async throws -> HTTPClient.Response) async throws -> HTTPClient.Response {
        guard let life = Self.life(of: url) else { return try await request() }
        let file = directory?.appending(path: SitemapDiskCache.stableName(url.absoluteString) + ".page")
        let stored = await Self.read(file, of: url)
        if !isForced, let stored, abs(now.timeIntervalSince(stored.readAt)) < (stored.isMissing ? life.missing : life.page) {
            if let file { SitemapDiskCache.touch(file) }
            return try stored.response()
        }
        do {
            return try await flights.run(url) { [weak self] in
                do {
                    let response = try await request()
                    if case .data(let data, _) = response, let file { await self?.keep(.init(isMissing: false, readAt: now, body: data), of: url, in: file) }
                    return response
                } catch {
                    if HTTPClient.isGone(error), let file { await self?.keep(.init(isMissing: true, readAt: now, body: Data()), of: url, in: file) }
                    throw error
                }
            }
        } catch {
            guard let stored, !stored.isMissing, now.timeIntervalSince(stored.readAt) < Self.longestUse else { throw error }
            switch FetchFailureKind(error) {
            case .paused, .offline, .transient, .browserCheck: return try stored.response()
            case .cancelled, .permanent: throw error
            }
        }
    }

    // MARK: Files

    private struct Stored: Sendable {
        var isMissing: Bool
        var readAt: Date
        var body: Data

        func response() throws -> HTTPClient.Response {
            if isMissing { throw HTTPClient.HTTPError.status(404) }
            return .data(body, HTTPValidators())
        }
    }

    @concurrent private nonisolated static func read(_ file: URL?, of url: URL) async -> Stored? {
        guard let file, var data = try? Data(contentsOf: file) else { return nil }
        #if canImport(Darwin)
        guard let plain = try? (data as NSData).decompressed(using: .lzfse) as Data else { return nil }
        data = plain
        #endif
        // Four lines, then the page as it came.
        var lines: [String] = [], start = data.startIndex
        while lines.count < 4 {
            guard let end = data[start...].firstIndex(of: UInt8(ascii: "\n")) else { return nil }
            lines.append(String(decoding: data[start..<end], as: UTF8.self))
            start = data.index(after: end)
        }
        guard lines[0] == formatLine, lines[1] == url.absoluteString, let seconds = TimeInterval(lines[2]) else { return nil }
        return Stored(isMissing: lines[3] == "404", readAt: Date(timeIntervalSince1970: seconds), body: Data(data[start...]))
    }

    private func keep(_ page: Stored, of url: URL, in file: URL) async {
        await Self.write(page, of: url, to: file)
        SitemapDiskCache.trim(directory, to: maxBytes)
    }

    @concurrent private nonisolated static func write(_ page: Stored, of url: URL, to file: URL) async {
        var data = Data("\(formatLine)\n\(url.absoluteString)\n\(page.readAt.timeIntervalSince1970)\n\(page.isMissing ? 404 : 200)\n".utf8)
        data.append(page.body)
        #if canImport(Darwin)
        guard let packed = try? (data as NSData).compressed(using: .lzfse) as Data else { return }
        data = packed
        #endif
        try? data.write(to: file, options: .atomic)
    }

    public func usedBytes() -> Int { SitemapDiskCache.files(in: directory).reduce(0) { $0 + $1.size } }

    public func removeAll() {
        for file in SitemapDiskCache.files(in: directory) { try? FileManager.default.removeItem(at: file.url) }
    }
}
