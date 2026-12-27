import Foundation

/// The NewsRo backup file, shared by the macOS and Windows apps. The format is documented in
/// docs/BACKUP-FORMAT.md; keep both in step.
public struct NewsBackup: Codable, Hashable, Sendable {
    public static let appID = "NewsRO"
    public static let currentSchemaVersion = 1
    public static let readHistoryLimit = 2000

    public var schemaVersion = Self.currentSchemaVersion
    public var app = Self.appID
    public var exportedAt: Date
    /// `"macos"` or `"windows"`.
    public var platform: String
    public var settings: Settings
    public var alerts: Alerts
    public var customSources: [Source]
    public var savedArticles: [SavedArticle]
    public var readHistory: [ReadMark]
    /// „Dosare inteligente"; nil in files written before they existed and by apps without them.
    public var smartFolders: [SmartFolder]?

    public init(exportedAt: Date, platform: String = "macos", settings: Settings = Settings(), alerts: Alerts = Alerts(),
                customSources: [Source] = [], savedArticles: [SavedArticle] = [], readHistory: [ReadMark] = [],
                smartFolders: [SmartFolder]? = nil) {
        self.exportedAt = exportedAt
        self.platform = platform
        self.settings = settings
        self.alerts = alerts
        self.customSources = customSources
        self.savedArticles = savedArticles
        self.readHistory = readHistory
        self.smartFolders = smartFolders
    }

    /// Every field is optional: an app writes what it has and ignores what it does not know.
    public struct Settings: Codable, Hashable, Sendable {
        /// 0 = only by hand.
        public var refreshIntervalMinutes: Int?
        /// `"system"`, `"light"` or `"dark"`.
        public var theme: String?
        public var readerFontScale: Double?
        public var hideNoise: Bool?
        public var disabledSources: [String]?
        public var maxStorageMB: Int?
        /// `"daily"`, `"every3Days"`, `"weekly"` or `"manual"`.
        public var autoClearInterval: String?
        public var quickFilters: QuickFilterDefaults?

        public init() {}
    }

    public struct QuickFilterDefaults: Codable, Hashable, Sendable {
        public var hardNewsOnly: Bool
        public var hideRead: Bool
        public var hideClickbait: Bool?

        public init(hardNewsOnly: Bool, hideRead: Bool, hideClickbait: Bool? = nil) {
            self.hardNewsOnly = hardNewsOnly
            self.hideRead = hideRead
            self.hideClickbait = hideClickbait
        }
    }

    public struct Alerts: Codable, Hashable, Sendable {
        public var isEnabled = false
        public var keywords: [String] = []
        public var watchedSources: [String] = []
        /// `"keywordOrSource"` or `"keywordInSources"`.
        public var matchMode = AlertSettings.MatchMode.keywordOrSource.rawValue
        public var quietHours: QuietHours?
        public var backgroundCheckMinutes: Int?

        public init() {}
    }

    public struct Source: Codable, Hashable, Sendable {
        public var id: String
        public var name: String
        public var feedURL: URL
        public var siteURL: URL
        public var logoURL: URL?
        public var accentHex: String?
        public var isWordPress: Bool
        public var isEnabled: Bool
    }

    public struct SavedArticle: Codable, Hashable, Sendable {
        /// Canonical URL: the article's identity on both platforms.
        public var canonicalURL: String
        public var url: URL
        public var source: String
        public var title: String
        public var summary: String
        public var imageURL: URL?
        public var category: String
        public var rawCategory: String?
        public var isNoise: Bool?
        public var author: String?
        public var publishedAt: Date
        public var hasVerifiedDate: Bool
        /// `"unknown"`, `"day"`, `"minute"` or `"second"`.
        public var datePrecision: String?
        public var savedAt: Date
        /// Full plain text, one block per line; nil when the article was saved but never opened.
        public var bodyText: String?
        /// The same text with its structure.
        public var blocks: [Block]?
        public var leadImageURL: URL?
        public var gallery: [URL]?
    }

    public struct ReadMark: Codable, Hashable, Sendable {
        public var url: String
        public var readAt: Date

        public init(url: String, readAt: Date) {
            self.url = url
            self.readAt = readAt
        }
    }

    /// `ArticleBlock` as a flat object with a `type` tag.
    public struct Block: Codable, Hashable, Sendable {
        public var type: String
        public var text: String?
        public var url: URL?
        public var caption: String?
        public var headers: [String]?
        public var rows: [[String]]?
        public var title: String?
        public var lines: [String]?
        public var platform: String?
        public var excerpt: String?

        public init(_ block: ArticleBlock) {
            switch block {
            case .paragraph(let text): type = "paragraph"; self.text = text
            case .heading(let text): type = "heading"; self.text = text
            case .quote(let text): type = "quote"; self.text = text
            case .listItem(let text): type = "listItem"; self.text = text
            case .image(let url, let caption): type = "image"; self.url = url; self.caption = caption
            case .table(let headers, let rows): type = "table"; self.headers = headers; self.rows = rows
            case .callout(let title, let lines): type = "callout"; self.title = title; self.lines = lines
            case .embedCard(let platform, let title, let excerpt, let url):
                type = "embedCard"; self.platform = platform.rawValue; self.title = title; self.excerpt = excerpt; self.url = url
            }
        }

        /// nil for a type this version does not know, or one missing what it needs.
        public var block: ArticleBlock? {
            switch type {
            case "paragraph": text.map(ArticleBlock.paragraph)
            case "heading": text.map(ArticleBlock.heading)
            case "quote": text.map(ArticleBlock.quote)
            case "listItem": text.map(ArticleBlock.listItem)
            case "image": url.flatMap { BackupCodec.isWeb($0) ? .image($0, caption: caption) : nil }
            case "table": rows.map { .table(headers: headers ?? [], rows: $0) }
            case "callout": lines.map { .callout(title: title, lines: $0) }
            case "embedCard":
                if let url, BackupCodec.isWeb(url), let platform = platform.flatMap(EmbedPlatform.init(rawValue:)) {
                    .embedCard(platform: platform, title: title ?? "", excerpt: excerpt ?? "", url: url)
                } else {
                    nil
                }
            default: nil
            }
        }
    }
}

// MARK: - App values

extension NewsBackup.Alerts {
    public init(_ settings: AlertSettings) {
        isEnabled = settings.isEnabled
        keywords = settings.keywords
        watchedSources = settings.watchedSources.map(\.rawValue).sorted()
        matchMode = settings.matchMode.rawValue
        quietHours = settings.quietHours
        backgroundCheckMinutes = settings.backgroundCheck.rawValue
    }

    public var isEmpty: Bool { keywords.isEmpty && watchedSources.isEmpty }

    /// The rules after an import. The master switch and `enabledAt` stay as they are on this
    /// computer: turning alerts on needs the system's permission, so the app does that itself.
    /// - Parameter sourceIDs: backup source id → id on this computer.
    public func applied(to current: AlertSettings, mode: BackupImportMode, sourceIDs: [String: String] = [:]) -> AlertSettings {
        var result = current
        let watched = Set(watchedSources.compactMap { NewsSource(rawValue: sourceIDs[$0] ?? $0) })
        switch mode {
        case .merge:
            let known = Set(current.keywords.map(RomanianText.normalize))
            result.keywords += keywords.filter { !known.contains(RomanianText.normalize($0)) }
            result.watchedSources.formUnion(watched)
        case .replaceSettings:
            result.keywords = keywords
            result.watchedSources = watched
            result.matchMode = AlertSettings.MatchMode(rawValue: matchMode) ?? current.matchMode
            result.quietHours = quietHours.map { QuietHours(startHour: $0.startHour, endHour: $0.endHour) }
            result.backgroundCheck = backgroundCheckMinutes.flatMap(AlertSettings.BackgroundCheck.init(rawValue:)) ?? current.backgroundCheck
        }
        return result
    }
}

extension NewsBackup.Source {
    public init(_ source: CustomSource) {
        self.init(id: source.id, name: source.name, feedURL: source.feedURL, siteURL: source.siteURL, logoURL: source.logoURL,
                  accentHex: source.accentHex, isWordPress: source.isWordPress, isEnabled: source.isEnabled)
    }

    var isValid: Bool {
        CustomSource.isCustomID(id) && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && BackupCodec.isWeb(feedURL) && BackupCodec.isWeb(siteURL)
    }

    func customSource(id: String, addedAt: Date) -> CustomSource {
        CustomSource(id: id, name: String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)), feedURL: feedURL, siteURL: siteURL,
                     logoURL: logoURL.flatMap { BackupCodec.isWeb($0) ? $0 : nil },
                     accentHex: CustomSource.hexValue(accentHex).map(CustomSource.hexString),
                     isWordPress: isWordPress, isEnabled: isEnabled, addedAt: addedAt)
    }
}

extension NewsBackup.SavedArticle {
    public init(_ article: Article, savedAt: Date, extracted: ExtractedArticle?) {
        self.init(
            canonicalURL: article.id, url: article.url, source: article.source.rawValue, title: article.title, summary: article.summary,
            imageURL: article.imageURL, category: article.category.rawValue, rawCategory: article.rawCategory, isNoise: article.isNoise,
            author: article.author, publishedAt: article.publishedAt, hasVerifiedDate: article.hasVerifiedDate,
            datePrecision: article.effectiveDatePrecision.rawValue, savedAt: savedAt,
            bodyText: extracted.map { $0.blocks.compactMap(ArticleTextFinder.text(of:)).joined(separator: "\n") },
            blocks: extracted?.blocks.map(NewsBackup.Block.init), leadImageURL: extracted?.leadImageURL, gallery: extracted?.gallery)
    }

    var isValid: Bool {
        BackupCodec.isWeb(url) && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && NewsSource(rawValue: source) != nil
    }

    /// - Parameter sourceIDs: backup source id → id on this computer.
    func article(sourceIDs: [String: String]) -> Article? {
        guard isValid, let source = NewsSource(rawValue: sourceIDs[source] ?? source) else { return nil }
        let precision: DatePrecision = hasVerifiedDate ? (datePrecision.flatMap(DatePrecision.init(rawValue:)) ?? .second) : .unknown
        return Article(id: source.isExternal ? ExternalURL.articleID(for: url) : URLCanonicalizer.canonical(url), source: source, title: title, summary: summary, url: url,
                       imageURL: imageURL.flatMap { BackupCodec.isWeb($0) ? $0 : nil }, publishedAt: publishedAt,
                       category: NewsCategory(rawValue: category) ?? .divers, rawCategory: rawCategory, isNoise: isNoise ?? false,
                       author: AuthorNormalizer.normalize(author), datePrecision: precision)
    }

    /// The offline text. Its format version stays empty, so the reader refreshes it from the page
    /// when online (videos are not part of a backup) and shows this copy otherwise.
    var extracted: ExtractedArticle? {
        var content = (blocks ?? []).compactMap(\.block)
        if content.isEmpty {
            content = (bodyText ?? "").split(separator: "\n").map { .paragraph(String($0)) }
        }
        guard !content.isEmpty else { return nil }
        var result = ExtractedArticle(title: title, author: author, publishedAt: hasVerifiedDate ? publishedAt : nil,
                                      publishedPrecision: datePrecision.flatMap(DatePrecision.init(rawValue:)),
                                      leadImageURL: (leadImageURL ?? imageURL).flatMap { BackupCodec.isWeb($0) ? $0 : nil },
                                      blocks: content, gallery: (gallery ?? []).filter(BackupCodec.isWeb), method: .sourceRules)
        result.formatVersion = nil
        return result
    }
}
