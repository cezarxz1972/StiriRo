import Foundation

/// Which fetch path produced an outlet's items.
public enum SourceStrategy: String, Sendable, Codable, Comparable {
    /// The outlet's primary endpoint and parser.
    case primary
    /// A secondary endpoint (RSS ↔ listing page, WordPress REST, alternate search route).
    case fallback
    /// The generic `<article>` / JSON-LD / link parser, used when site selectors broke.
    case generic

    public var label: String {
        switch self {
        case .primary: "Primar"
        case .fallback: "Fallback"
        case .generic: "Generic"
        }
    }

    public static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }
    private var rank: Int {
        switch self {
        case .primary: 0
        case .fallback: 1
        case .generic: 2
        }
    }
}

/// The part of the app a fetch served.
public enum SourceChannel: String, Sendable, CaseIterable, Codable {
    case feed, latest, archive

    public var label: String {
        switch self {
        case .feed: "Flux"
        case .latest: "Ultimele"
        case .archive: "Arhivă"
        }
    }
}

/// Green / amber / red indicator.
public enum SourceHealthLevel: Int, Sendable, Comparable {
    case healthy = 0
    case degraded = 1
    case down = 2

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// One passive observation of an outlet, taken from a real fetch the app made anyway.
public struct SourceHealthSnapshot: Sendable, Equatable {
    public var source: NewsSource
    public var channel: SourceChannel
    public var checkedAt: Date
    /// Last HTTP status seen on the path that produced the result (or the last failure).
    public var httpStatus: Int?
    public var itemCount: Int
    public var strategy: SourceStrategy
    /// Short endpoint label, e.g. "RSS", "Pagina principală", "WordPress REST".
    public var endpoint: String
    /// Why the primary path (or every path) failed, in Romanian; nil when the primary worked.
    public var error: String?

    public init(source: NewsSource, channel: SourceChannel, checkedAt: Date = .now, httpStatus: Int?, itemCount: Int,
                strategy: SourceStrategy, endpoint: String, error: String? = nil) {
        self.source = source
        self.channel = channel
        self.checkedAt = checkedAt
        self.httpStatus = httpStatus
        self.itemCount = itemCount
        self.strategy = strategy
        self.endpoint = endpoint
        self.error = error
    }

    public var level: SourceHealthLevel {
        if itemCount == 0 && error != nil { return .down }
        return strategy == .primary ? .healthy : .degraded
    }
}

/// Everything known about one outlet, for the Settings table.
public struct SourceHealthReport: Sendable, Equatable, Identifiable {
    public var source: NewsSource
    public var channels: [SourceChannel: SourceHealthSnapshot]

    public var id: NewsSource { source }

    /// The snapshot the table row shows: the feed, else Latest, else archive.
    public var primary: SourceHealthSnapshot? {
        channels[.feed] ?? channels[.latest] ?? channels[.archive]
    }

    /// Worst of feed and Latest (an empty archive search is not an outage); nil = never checked.
    public var level: SourceHealthLevel? {
        let live = [channels[.feed], channels[.latest]].compactMap { $0 }
        if let worst = live.map(\.level).max() { return worst }
        return channels[.archive]?.level
    }

    public var lastChecked: Date? { channels.values.map(\.checkedAt).max() }
}

/// In-memory health of each outlet, updated only by fetches the app already makes (no polling,
/// no timers, a few hundred bytes). Shared by the feed, Latest and archive services.
public actor SourceHealthTracker {
    public static let shared = SourceHealthTracker()

    private var entries: [NewsSource: [SourceChannel: SourceHealthSnapshot]] = [:]

    public init() {}

    public func record(_ snapshot: SourceHealthSnapshot) {
        entries[snapshot.source, default: [:]][snapshot.channel] = snapshot
    }

    public func snapshot(_ source: NewsSource, _ channel: SourceChannel) -> SourceHealthSnapshot? {
        entries[source]?[channel]
    }

    /// One report per outlet, in sidebar order (outlets never checked have no channels).
    public func reports() -> [SourceHealthReport] {
        NewsSource.allCases.map { SourceHealthReport(source: $0, channels: entries[$0] ?? [:]) }
    }

    public func reset() {
        entries = [:]
    }
}
