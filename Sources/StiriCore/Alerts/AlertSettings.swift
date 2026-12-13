import Foundation

/// The user's alert rules: keyword watchlist, watched outlets, quiet hours and the optional
/// background check. Persisted as JSON in `ArticleStore` (meta table).
public struct AlertSettings: Codable, Hashable, Sendable {
    /// How keywords and watched outlets combine.
    public enum MatchMode: String, Codable, CaseIterable, Sendable, Identifiable {
        /// Any keyword (in any outlet) OR any story from a watched outlet.
        case keywordOrSource
        /// A keyword, but only in the watched outlets (all outlets when none is watched).
        case keywordInSources

        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .keywordOrSource: "Orice cuvânt-cheie SAU sursă urmărită"
            case .keywordInSources: "Cuvânt-cheie doar în sursele selectate"
            }
        }
    }

    /// Optional background check while the window is hidden (paused in Low Power Mode).
    public enum BackgroundCheck: Int, Codable, CaseIterable, Sendable, Identifiable {
        case off = 0
        case fifteen = 15
        case thirty = 30

        public var id: Int { rawValue }
        public var label: String {
            switch self {
            case .off: "Dezactivată"
            case .fifteen: "La 15 minute"
            case .thirty: "La 30 de minute"
            }
        }
        public var seconds: TimeInterval? { self == .off ? nil : TimeInterval(rawValue * 60) }
    }

    /// Master switch ("Notificări active"); off until the user enables it.
    public var isEnabled: Bool
    public var keywords: [String]
    public var watchedSources: Set<NewsSource>
    public var matchMode: MatchMode
    public var quietHours: QuietHours?
    public var backgroundCheck: BackgroundCheck
    /// When alerts were last switched on: nothing published earlier ever notifies.
    public var enabledAt: Date?

    public init(
        isEnabled: Bool = false,
        keywords: [String] = [],
        watchedSources: Set<NewsSource> = [],
        matchMode: MatchMode = .keywordOrSource,
        quietHours: QuietHours? = nil,
        backgroundCheck: BackgroundCheck = .off,
        enabledAt: Date? = nil
    ) {
        self.isEnabled = isEnabled
        self.keywords = keywords
        self.watchedSources = watchedSources
        self.matchMode = matchMode
        self.quietHours = quietHours
        self.backgroundCheck = backgroundCheck
        self.enabledAt = enabledAt
    }

    /// True when at least one rule could match something.
    public var hasRules: Bool { !normalizedKeywords.isEmpty || (matchMode == .keywordOrSource && !watchedSources.isEmpty) }

    /// Folded, de-duplicated keywords ("Alertă  Meteo" → "alerta meteo").
    public var normalizedKeywords: [String] {
        var seen = Set<String>()
        return keywords.compactMap { keyword in
            let folded = RomanianText.normalize(keyword).split(separator: " ").joined(separator: " ")
            guard !folded.isEmpty, seen.insert(folded).inserted else { return nil }
            return folded
        }
    }

    /// Parses "guvern, buget; alertă meteo" into trimmed, de-duplicated chips (original spelling kept).
    public static func parseKeywords(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty && seen.insert(RomanianText.normalize($0)).inserted }
    }
}

/// Hours during which no notification is shown (e.g. 23:00–07:00, wrapping midnight).
public struct QuietHours: Codable, Hashable, Sendable {
    public var startHour: Int
    public var endHour: Int

    public init(startHour: Int, endHour: Int) {
        self.startHour = min(max(startHour, 0), 23)
        self.endHour = min(max(endHour, 0), 23)
    }

    /// Whether `date` falls in the quiet window, in `timeZone` (default: the Mac's own).
    public func contains(_ date: Date, timeZone: TimeZone = .current) -> Bool {
        guard startHour != endHour else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let hour = calendar.component(.hour, from: date)
        return startHour < endHour
            ? (hour >= startHour && hour < endHour)
            : (hour >= startHour || hour < endHour)
    }

    public var label: String {
        String(format: "%02d:00–%02d:00", startHour, endHour)
    }
}
