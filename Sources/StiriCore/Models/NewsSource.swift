import Foundation

/// The Romanian outlets ȘtiriRO aggregates.
public enum NewsSource: String, Codable, CaseIterable, Sendable, Identifiable {
    case digi24
    case protv
    case observator
    case agerpres
    case kanald
    case hotnews

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .digi24: "Digi24"
        case .protv: "Știrile ProTV"
        case .observator: "Observator"
        case .agerpres: "Agerpres"
        case .kanald: "Kanal D"
        case .hotnews: "HotNews"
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
        }
    }

    /// Bundled logo resource name (Resources/Logos/<name>.png), from the outlet's own site.
    public var logoResource: String {
        switch self {
        case .digi24: "digi24"
        case .protv: "protv"
        case .observator: "observator"
        case .agerpres: "agerpres"
        case .kanald: "kanald"
        case .hotnews: "hotnews"
        }
    }

    /// Official dark-appearance logo variant, when the outlet publishes one.
    public var darkLogoResource: String? {
        self == .agerpres ? "agerpres-dark" : nil
    }

    /// Logos whose artwork is dark or low-contrast on dark surfaces get a light plate in Dark Mode.
    public var needsLightPlateInDarkMode: Bool {
        switch self {
        case .observator, .hotnews, .kanald: true
        case .digi24, .protv, .agerpres: false
        }
    }

    /// Square-ish logos (tiles) versus horizontal wordmarks; drives sizing.
    public var logoIsSquare: Bool {
        switch self {
        case .digi24, .protv, .kanald: true
        case .observator, .agerpres, .hotnews: false
        }
    }

    /// Brand tint as a hex RGB value, used for placeholders.
    public var brandHex: UInt32 {
        switch self {
        case .digi24: 0x2B3FC4
        case .protv: 0xC8102E
        case .observator: 0xE2231A
        case .agerpres: 0x1F3A8A
        case .kanald: 0x5A5A5A
        case .hotnews: 0x2145AC
        }
    }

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
        }
    }

    /// Detects the source of an article URL from its host.
    public init?(articleURL: URL) {
        guard let host = articleURL.host()?.lowercased() else { return nil }
        let match = Self.allCases.first { source in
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
