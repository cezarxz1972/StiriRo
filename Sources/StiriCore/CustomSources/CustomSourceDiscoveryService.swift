import Foundation

/// What "Adaugă sursa" found for a pasted address.
public struct DiscoveredSource: Sendable {
    public var feedURL: URL
    public var siteURL: URL
    public var name: String
    public var isWordPress: Bool
    public var format: FeedFormat
    public var channel: FeedChannel
    /// Logo candidates, best first (download with `CustomSourceDiscoveryService.downloadLogo`).
    public var logoCandidates: [LogoCandidate]
    /// The feed's current items, mapped once the source id is known.
    public var items: [RSSItem]
}

extension DiscoveredSource {
    /// The definition to store, with a collision-free id.
    public func makeSource(existingIDs: Set<String>, now: Date = .now) -> CustomSource {
        let id = CustomSource.makeID(siteURL: siteURL, existing: existingIDs)
        return CustomSource(id: id, name: name, feedURL: feedURL, siteURL: siteURL, isWordPress: isWordPress, addedAt: now)
    }

    /// The feed's items as articles of `source`.
    public func articles(for source: CustomSource, now: Date = .now) -> [Article] {
        CustomFeedParser.articles(from: items, source: source.source, now: now)
    }
}

/// Convenience presets shown as chips in Settings: plain addresses that go through the same
/// discovery pipeline as anything the user pastes (no special-case parser).
public struct CustomSourcePreset: Sendable, Identifiable, Equatable {
    public var name: String
    public var address: String
    public var id: String { address }

    public static let suggestions: [CustomSourcePreset] = [
        CustomSourcePreset(name: "G4Media", address: "https://www.g4media.ro/feed"),
        CustomSourcePreset(name: "Euronews RO", address: "https://www.euronews.ro"),
        CustomSourcePreset(name: "Economedia", address: "https://economedia.ro/feed"),
        CustomSourcePreset(name: "SpotMedia", address: "https://spotmedia.ro/feed"),
    ]

    /// Hosts already covered by a custom source hide their chip.
    public func isAdded(in sources: [CustomSource]) -> Bool {
        guard let url = FeedDiscovery.normalizeInput(address) else { return false }
        let host = FeedDiscovery.canonicalKey(FeedDiscovery.siteRoot(of: url))
        return sources.contains { FeedDiscovery.canonicalKey(FeedDiscovery.siteRoot(of: $0.siteURL)) == host
            || FeedDiscovery.canonicalKey(FeedDiscovery.siteRoot(of: $0.feedURL)) == host }
    }
}

/// Outcome of an OPML import, for the summary line.
public struct OPMLImportSummary: Sendable, Equatable {
    public var added: Int = 0
    public var duplicates: Int = 0
    public var failed: Int = 0

    public init(added: Int = 0, duplicates: Int = 0, failed: Int = 0) {
        self.added = added
        self.duplicates = duplicates
        self.failed = failed
    }

    /// "Am importat 4 surse noi (1 deja existentă)".
    public var message: String {
        func sources(_ n: Int) -> String { n == 1 ? "o sursă nouă" : "\(n) surse noi" }
        var text = added == 0 ? "Nicio sursă nouă importată" : "Am importat \(sources(added))"
        var notes: [String] = []
        if duplicates > 0 { notes.append(duplicates == 1 ? "1 deja existentă" : "\(duplicates) deja existente") }
        if failed > 0 { notes.append(failed == 1 ? "1 indisponibilă" : "\(failed) indisponibile") }
        if !notes.isEmpty { text += " (" + notes.joined(separator: ", ") + ")" }
        return text
    }
}

public enum CustomSourceError: Error, Sendable, Equatable, LocalizedError {
    case invalidAddress
    case unreachable(String)
    case noFeedFound
    case alreadyAdded(String)

    public var errorDescription: String? {
        switch self {
        case .invalidAddress: "Adresa nu este validă. Lipește un link de tipul https://www.site.ro sau https://www.site.ro/feed."
        case .unreachable(let reason): "Site-ul nu răspunde (\(reason))."
        case .noFeedFound: "Nu am găsit niciun flux RSS sau Atom la această adresă."
        case .alreadyAdded(let name): "Sursa „\(name)” este deja adăugată."
        }
    }
}

/// Turns any pasted address (feed URL or plain site) into a custom source definition: feed
/// auto-discovery, clean name, WordPress detection and logo candidates. Every request has a
/// strict 6 s budget; nothing here touches the store.
public actor CustomSourceDiscoveryService {
    private let client: any HTTPFetching
    private let requestTimeout: Duration

    public init(client: any HTTPFetching = HTTPClient(timeout: 6), requestTimeout: Duration = .seconds(6)) {
        self.client = client
        self.requestTimeout = requestTimeout
    }

    public func discover(_ input: String) async throws -> DiscoveredSource {
        guard let url = FeedDiscovery.normalizeInput(input) else { throw CustomSourceError.invalidAddress }
        var homepageHTML: String?
        var found: (url: URL, feed: ParsedFeed)?

        let first = await fetch(url)
        switch first {
        case .success(let data):
            if let feed = Self.feed(in: data) {
                found = (url, feed)
            } else {
                let html = Self.text(data)
                homepageHTML = html
                for link in FeedDiscovery.alternateFeedLinks(html: html, baseURL: url).prefix(4) {
                    if case .success(let body) = await fetch(link), let feed = Self.feed(in: body) {
                        found = (link, feed)
                        break
                    }
                }
            }
        case .failure(let reason):
            // A bare site that refuses the homepage may still serve /feed; a direct feed URL that
            // fails is reported as unreachable.
            if url.path().count > 1 { throw CustomSourceError.unreachable(reason) }
        }
        if found == nil {
            for probe in FeedDiscovery.probeURLs(for: url) where probe != url {
                if Task.isCancelled { break }
                if case .success(let body) = await fetch(probe), let feed = Self.feed(in: body) {
                    found = (probe, feed)
                    break
                }
            }
        }
        guard let (feedURL, feed) = found else {
            if case .failure(let reason) = first { throw CustomSourceError.unreachable(reason) }
            throw CustomSourceError.noFeedFound
        }

        let channelLink = FeedDiscovery.normalizeInput(feed.channel.link)
        let siteURL = channelLink.map(FeedDiscovery.siteRoot(of:)) ?? FeedDiscovery.siteRoot(of: feedURL)
        if homepageHTML == nil || FeedDiscovery.siteRoot(of: url) != siteURL {
            if case .success(let data) = await fetch(siteURL) { homepageHTML = Self.text(data) }
        }
        var isWordPress = FeedDiscovery.detectWordPress(generator: feed.channel.generator, html: homepageHTML, items: feed.items)
        if isWordPress == nil, let probe = WordPressSite(siteURL).probeURL, case .success(let data) = await fetch(probe) {
            isWordPress = FeedDiscovery.isWordPressProbeAnswer(data)
        }
        let siteName = homepageHTML.flatMap(FeedDiscovery.siteName(html:))
        let name = FeedDiscovery.cleanName(siteName ?? feed.channel.title, fallbackHost: siteURL.host())
        let logos = SourceLogoDiscovery.candidates(homepageHTML: homepageHTML, siteURL: siteURL, channel: feed.channel)
        return DiscoveredSource(feedURL: feedURL, siteURL: siteURL, name: name, isWordPress: isWordPress ?? false,
                                format: feed.format, channel: feed.channel, logoCandidates: logos, items: feed.items)
    }

    /// Logo candidates for an existing source ("Actualizează logo").
    public func logoCandidates(for source: CustomSource) async -> [LogoCandidate] {
        var html: String?
        if case .success(let data) = await fetch(source.siteURL) { html = Self.text(data) }
        var channel: FeedChannel?
        if case .success(let data) = await fetch(source.feedURL) { channel = Self.feed(in: data)?.channel }
        return SourceLogoDiscovery.candidates(homepageHTML: html, siteURL: source.siteURL, channel: channel)
    }

    /// The first candidate (in quality order) that downloads as a real raster image; at most
    /// `maxAttempts` requests.
    public func downloadLogo(_ candidates: [LogoCandidate], maxAttempts: Int = 8) async -> (url: URL, data: Data)? {
        for candidate in candidates.prefix(maxAttempts) {
            if Task.isCancelled { return nil }
            if case .success(let data) = await fetch(candidate.url), LogoImageValidator.format(of: data) != nil {
                return (candidate.url, data)
            }
        }
        return nil
    }

    // MARK: Helpers

    enum Fetched: Sendable {
        case success(Data)
        case failure(String)
    }

    private func fetch(_ url: URL) async -> Fetched {
        let client = client
        let outcome = await withTimeout(requestTimeout) { await FetchOutcome.attempt(client, url) }
        switch outcome {
        case .data(let data, _, _)?: return data.isEmpty ? .failure("răspuns gol") : .success(data)
        case .notModified?: return .failure("răspuns gol")
        case .failed(_, let reason)?: return .failure(reason)
        case nil: return .failure("timp de așteptare depășit")
        }
    }

    static func feed(in data: Data) -> ParsedFeed? {
        guard CustomFeedParser.looksLikeFeed(data), let feed = try? CustomFeedParser.parse(data) else { return nil }
        return feed.items.isEmpty && feed.channel.title.isEmpty ? nil : feed
    }

    static func text(_ data: Data) -> String {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
    }
}
