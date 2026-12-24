import Foundation

/// An outlet NewsRo aggregates: one of the six built-in Romanian outlets, or a user-added RSS /
/// Atom source (`custom:<slug>`, see `CustomSource`).
///
/// A struct with static members rather than an enum, so any number of custom sources flow
/// through the same code paths (feeds, clustering, SQLite, FTS5, sidebar, search, alerts,
/// briefing, date edition, source health). The six built-in raw values are unchanged
/// (`digi24`, `protv`, `observator`, `agerpres`, `kanald`, `hotnews`) and a source still
/// encodes as that bare string, so every stored row and `Codable` payload decodes as before.
public struct NewsSource: RawRepresentable, Hashable, Codable, Sendable, Identifiable, CaseIterable, Comparable,
    CustomStringConvertible {
    public let rawValue: String

    /// Accepts the six built-in ids and well-formed custom ids; anything else is nil (as the
    /// former enum did), so a corrupt value never becomes a phantom source.
    public init?(rawValue: String) {
        guard Self.builtInIDs.contains(rawValue) || CustomSource.isCustomID(rawValue) || Self.isExternalID(rawValue) else { return nil }
        self.rawValue = rawValue
    }

    private init(builtIn id: String) { rawValue = id }

    public static let digi24 = NewsSource(builtIn: "digi24")
    public static let protv = NewsSource(builtIn: "protv")
    public static let observator = NewsSource(builtIn: "observator")
    public static let agerpres = NewsSource(builtIn: "agerpres")
    public static let kanald = NewsSource(builtIn: "kanald")
    public static let hotnews = NewsSource(builtIn: "hotnews")

    /// The six outlets shipped with the app, in their historical order.
    public static let builtIn: [NewsSource] = [.digi24, .protv, .observator, .agerpres, .kanald, .hotnews]
    private static let builtInIDs: Set<String> = ["digi24", "protv", "observator", "agerpres", "kanald", "hotnews"]

    /// Every active outlet: the six built-in ones, then the enabled custom sources in the order
    /// they were added. Read wherever the app iterates "all sources".
    public static var allCases: [NewsSource] { builtIn + CustomSourceRegistry.shared.enabledSources }

    public var id: String { rawValue }
    public var description: String { rawValue }

    public var isCustom: Bool { CustomSource.isCustomID(rawValue) }
    public var isBuiltIn: Bool { Self.builtInIDs.contains(rawValue) }

    // MARK: External pages („Deschide link în Reader")

    /// Tag shown with articles opened from an arbitrary link (⇧⌘O) and saved offline.
    public static let externalTag = "Extern / Web"
    static let externalPrefix = "web:"

    /// `web:<domain>`: an article opened from any link, outside the aggregated outlets. Never in
    /// `allCases`, so no feed, Latest, archive or alert ever fetches it.
    public static func external(domain: String) -> NewsSource {
        let cleaned = ExternalURL.cleanDomain(domain)
        return NewsSource(rawValue: externalPrefix + (cleaned.isEmpty ? "web.local" : cleaned)) ?? .digi24
    }

    public var isExternal: Bool { Self.isExternalID(rawValue) }

    /// The site's domain for an external source (`nytimes.com`), nil otherwise.
    public var externalDomain: String? { isExternal ? String(rawValue.dropFirst(Self.externalPrefix.count)) : nil }

    static func isExternalID(_ raw: String) -> Bool {
        guard raw.hasPrefix(externalPrefix), raw.count <= 120 else { return false }
        let domain = raw.dropFirst(externalPrefix.count)
        return domain.contains(".") && !domain.hasPrefix(".") && !domain.hasSuffix(".")
            && domain.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "." || $0 == "-") }
    }

    /// The user's definition of a custom source (nil for built-in or removed sources).
    public var custom: CustomSource? { isCustom ? CustomSourceRegistry.shared.definition(for: rawValue) : nil }

    /// Built-in order first, then custom sources by when they were added.
    public static func < (a: NewsSource, b: NewsSource) -> Bool {
        let ia = builtIn.firstIndex(of: a), ib = builtIn.firstIndex(of: b)
        switch (ia, ib) {
        case let (x?, y?): return x < y
        case (.some, nil): return true
        case (nil, .some): return false
        case (nil, nil):
            let da = a.custom?.addedAt, db = b.custom?.addedAt
            if let da, let db, da != db { return da < db }
            return a.rawValue < b.rawValue
        }
    }

    // MARK: Codable (a bare string, exactly like the former enum)

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let source = NewsSource(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown source \(raw)")
        }
        self = source
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    // MARK: Presentation

    public var displayName: String {
        switch self {
        case .digi24: "Digi24"
        case .protv: "Știrile ProTV"
        case .observator: "Observator"
        case .agerpres: "Agerpres"
        case .kanald: "Kanal D"
        case .hotnews: "HotNews"
        default: externalDomain ?? custom?.name ?? CustomSource.fallbackName(forID: rawValue)
        }
    }

    /// Text shown only if the bundled logo cannot be decoded.
    public var wordmark: String {
        switch self {
        case .digi24: "DIGI24"
        case .protv: "PROTV"
        case .observator: "OBSERVATOR"
        case .agerpres: "AGERPRES"
        case .kanald: "KANAL D"
        case .hotnews: "HotNews"
        default: displayName
        }
    }

    /// Bundled logo resource name (Resources/Logos/<name>.png), from the outlet's own site.
    /// Custom sources have none: their logo lives in Application Support/StiriRO/CustomLogos.
    public var logoResource: String { rawValue }

    /// Official dark-appearance logo variant, when the outlet publishes one.
    public var darkLogoResource: String? {
        self == .agerpres ? "agerpres-dark" : nil
    }

    /// Logos whose artwork is dark or low-contrast on dark surfaces get a light plate in Dark Mode.
    /// (Custom logos are measured when loaded; see the app's `LogoStore`.)
    public var needsLightPlateInDarkMode: Bool {
        switch self {
        case .observator, .hotnews, .kanald: true
        default: false
        }
    }

    /// Square-ish logos (tiles) versus horizontal wordmarks; drives sizing.
    public var logoIsSquare: Bool {
        switch self {
        case .observator, .agerpres, .hotnews: false
        default: true
        }
    }

    /// Brand tint as a hex RGB value, used for placeholders and monogram badges.
    public var brandHex: UInt32 {
        switch self {
        case .digi24: 0x2B3FC4
        case .protv: 0xC8102E
        case .observator: 0xE2231A
        case .agerpres: 0x1F3A8A
        case .kanald: 0x5A5A5A
        case .hotnews: 0x2145AC
        default: CustomSource.hexValue(custom?.accentHex) ?? CustomSource.defaultAccent(forID: rawValue)
        }
    }

    /// One or two letters for a monogram badge ("G4", "EC").
    public var monogram: String { CustomSource.monogram(for: displayName) }

    /// How the outlet's article list is obtained.
    public enum FeedKind: Sendable {
        /// A standard RSS 2.0 feed.
        case rss(URL)
        /// No usable public RSS: the article list is parsed from the homepage itself.
        case homepage
    }

    public var feedKind: FeedKind {
        switch self {
        case .digi24: .rss(Self.url("https://www.digi24.ro/rss"))
        case .protv: .rss(Self.url("https://rss.stirileprotv.ro/"))
        case .observator: .rss(Self.url("https://observatornews.ro/rss/"))
        // agerpres.ro/rss redirects to a third-party proxy, so it is not used.
        case .agerpres: .homepage
        case .kanald: .rss(Self.url("https://www.kanald.ro/feed"))
        case .hotnews: .rss(Self.url("https://hotnews.ro/feed"))
        default: custom.map { .rss($0.feedURL) } ?? .homepage
        }
    }

    public var homepageURL: URL {
        switch self {
        case .digi24: Self.url("https://www.digi24.ro")
        case .protv: Self.url("https://stirileprotv.ro")
        case .observator: Self.url("https://observatornews.ro")
        case .agerpres: Self.url("https://agerpres.ro")
        case .kanald: Self.url("https://www.kanald.ro")
        case .hotnews: Self.url("https://hotnews.ro")
        default: externalDomain.flatMap { URL(string: "https://\($0)") } ?? custom?.siteURL ?? Self.url("https://localhost")
        }
    }

    /// A WordPress site whose REST API serves search, author and date archives (HotNews, and
    /// custom sources detected as WordPress).
    public var isWordPress: Bool {
        self == .hotnews || custom?.isWordPress == true
    }

    /// Detects the source of an article URL from its host (built-in and enabled custom sources).
    public init?(articleURL: URL) {
        guard let host = articleURL.host()?.lowercased() else { return nil }
        // protv.md is another newsroom, never Știrile ProTV (only a source the user added for it matches).
        let isForeign = ProTVArchiveService.isForeign(articleURL)
        let match = Self.allCases.first { source in
            if isForeign, source == .protv { return false }
            guard let sourceHost = source.homepageURL.host()?.lowercased() else { return false }
            let bare = sourceHost.hasPrefix("www.") ? String(sourceHost.dropFirst(4)) : sourceHost
            return host == bare || host.hasSuffix("." + bare)
        }
        guard let match else { return nil }
        self = match
    }

    private static func url(_ string: String) -> URL {
        URL(string: string) ?? URL(fileURLWithPath: "/")
    }
}
