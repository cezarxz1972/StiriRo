import Foundation

/// A value that travels between Macs in `NewsRO-Sync.json`.
public protocol SyncValue: Codable, Hashable, Sendable {
    /// Orders two different values written at the very same moment, so every Mac picks the same one.
    var tieKey: String { get }
    /// The winning value completed with what only the other copy has (offline text).
    func completed(with other: Self) -> Self
}

extension SyncValue {
    public var tieKey: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    public func completed(with other: Self) -> Self { self }
}

/// One entity with its last-writer-wins clock. A deletion is a record too (a tombstone:
/// `deletedAt` set, no value), so it wins over older copies on other Macs.
public struct SyncRecord<Value: SyncValue>: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    /// Milliseconds since 1970: whole numbers survive JSON and SQLite unchanged.
    private let updated: Int64
    private let deleted: Int64?
    public private(set) var value: Value?

    public init(id: String, updatedAt: Date, value: Value) {
        self.id = id
        updated = SyncClock.milliseconds(updatedAt)
        deleted = nil
        self.value = value
    }

    public init(id: String, deletedAt: Date) {
        self.id = id
        updated = SyncClock.milliseconds(deletedAt)
        deleted = updated
        value = nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, updated = "updatedAt", deleted = "deletedAt", value
    }

    public var updatedAt: Date { SyncClock.date(updated) }
    public var deletedAt: Date? { deleted.map(SyncClock.date) }
    public var isDeleted: Bool { deleted != nil || value == nil }

    /// Last writer wins; at the same millisecond a deletion wins, then the greater `tieKey`.
    /// Symmetric and idempotent, whatever the order the copies meet in.
    public static func merge(_ a: Self, _ b: Self) -> Self {
        guard a != b else { return a }
        var (winner, loser) = a.wins(over: b) ? (a, b) : (b, a)
        if !winner.isDeleted, !loser.isDeleted, let kept = winner.value, let other = loser.value {
            winner.value = kept.completed(with: other)
        }
        return winner
    }

    private func wins(over other: Self) -> Bool {
        if updated != other.updated { return updated > other.updated }
        if isDeleted != other.isDeleted { return isDeleted }
        guard let value, let theirs = other.value, value != theirs else { return true }
        return value.tieKey >= theirs.tieKey
    }
}

/// Whole milliseconds, the resolution of every sync timestamp.
public enum SyncClock {
    public static func milliseconds(_ date: Date) -> Int64 {
        let value = (date.timeIntervalSince1970 * 1000).rounded()
        return value.isFinite && abs(value) < 9e15 ? Int64(value) : 0
    }

    public static func date(_ milliseconds: Int64) -> Date { Date(timeIntervalSince1970: Double(milliseconds) / 1000) }
    public static func rounded(_ date: Date) -> Date { self.date(milliseconds(date)) }
}

// MARK: - Values

/// A Salvate entry with its offline text.
public struct SyncedArticle: SyncValue {
    public var article: Article
    public var content: ExtractedArticle?
    /// When the text was read (milliseconds since 1970): the newest text wins on its own.
    public var contentUpdatedAt: Int64?

    public init(article: Article, content: ExtractedArticle? = nil, contentDate: Date? = nil) {
        self.article = article
        self.content = content
        contentUpdatedAt = content == nil ? nil : contentDate.map(SyncClock.milliseconds) ?? 0
    }

    /// Only the metadata decides: the text is settled by `completed(with:)`.
    public var tieKey: String { SyncedVisit(article: article).tieKey }

    public func completed(with other: Self) -> Self {
        guard let theirs = other.content else { return self }
        guard let content else { return taking(other) }
        guard content != theirs || contentUpdatedAt != other.contentUpdatedAt else { return self }
        let mine = contentUpdatedAt ?? 0, their = other.contentUpdatedAt ?? 0
        if mine != their { return mine > their ? self : taking(other) }
        return Self.key(content) >= Self.key(theirs) ? self : taking(other)
    }

    private func taking(_ other: Self) -> Self {
        var copy = self
        copy.content = other.content
        copy.contentUpdatedAt = other.contentUpdatedAt
        return copy
    }

    private static func key(_ content: ExtractedArticle) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(content)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// A reading-history entry.
public struct SyncedVisit: SyncValue {
    public var article: Article
    public init(article: Article) { self.article = article }
}

/// "This URL was read": carries nothing but its record's id and time.
public struct SyncedReadMark: SyncValue {
    public init() {}
}

/// A preference: a switch, a number or a list. Never a path or anything about one Mac.
public enum SyncSettingValue: SyncValue {
    case bool(Bool)
    case number(Double)
    case strings([String])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else {
            self = .strings(try container.decode([String].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .strings(let value): try container.encode(value)
        }
    }
}

extension CustomSource: SyncValue {}
extension SmartFolder: SyncValue {}

extension AlertSettings: SyncValue {
    /// Spelled out: a set encodes in a different order on every launch.
    public var tieKey: String {
        [isEnabled ? "1" : "0", keywords.joined(separator: "\u{1F}"), watchedSources.map(\.rawValue).sorted().joined(separator: "\u{1F}"),
         matchMode.rawValue, quietHours?.label ?? "", String(backgroundCheck.rawValue),
         enabledAt.map { String(SyncClock.milliseconds($0)) } ?? ""].joined(separator: "\u{1E}")
    }
}

// MARK: - Payload

/// Everything NewsRo keeps in step between Macs: one versioned document in a folder the user
/// chose. Pure values: merging two payloads gives the same result on every Mac, in any order.
public struct SyncPayload: Codable, Hashable, Sendable {
    /// Bumped when an older NewsRo could no longer read the file without losing something.
    public static let currentVersion = 1
    public static let tombstoneLifetime: TimeInterval = 90 * 24 * 3600
    public static let historyLimit = 2000

    public var formatVersion = SyncPayload.currentVersion
    public var savedArticles: [SyncRecord<SyncedArticle>] = []
    public var readHistory: [SyncRecord<SyncedVisit>] = []
    public var readMarks: [SyncRecord<SyncedReadMark>] = []
    public var customSources: [SyncRecord<CustomSource>] = []
    public var smartFolders: [SyncRecord<SmartFolder>] = []
    /// One record, `alerts`.
    public var alerts: [SyncRecord<AlertSettings>] = []
    /// One record per preference, so two Macs changing different ones both keep their change.
    public var settings: [SyncRecord<SyncSettingValue>] = []

    public init() {}

    public static let alertsID = "alerts"

    public static func merge(_ a: SyncPayload, _ b: SyncPayload, now: Date = .now) -> SyncPayload {
        var result = SyncPayload()
        result.savedArticles = merge(a.savedArticles, b.savedArticles, now: now)
        result.readHistory = merge(a.readHistory, b.readHistory, limit: historyLimit, now: now)
        result.readMarks = merge(a.readMarks, b.readMarks, limit: historyLimit, now: now)
        result.customSources = merge(a.customSources, b.customSources, now: now)
        result.smartFolders = merge(a.smartFolders, b.smartFolders, now: now)
        result.alerts = merge(a.alerts, b.alerts, now: now)
        result.settings = merge(a.settings, b.settings, now: now)
        return result
    }

    /// Union by id, sorted by id (so equal content is an equal file). Tombstones older than 90
    /// days go; of the live records only the newest `limit` stay.
    static func merge<Value>(_ a: [SyncRecord<Value>], _ b: [SyncRecord<Value>], limit: Int? = nil, now: Date) -> [SyncRecord<Value>] {
        var records: [String: SyncRecord<Value>] = [:]
        records.reserveCapacity(max(a.count, b.count))
        for record in a + b {
            records[record.id] = records[record.id].map { .merge($0, record) } ?? record
        }
        let expiry = now.addingTimeInterval(-tombstoneLifetime)
        var kept = records.values.filter { !$0.isDeleted || $0.updatedAt >= expiry }
        if let limit, kept.count(where: { !$0.isDeleted }) > limit {
            let live = kept.filter { !$0.isDeleted }.sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }.prefix(limit)
            kept = kept.filter(\.isDeleted) + live
        }
        return kept.sorted { $0.id < $1.id }
    }

    /// Records of `self` that `other` lacks or has in another version.
    public func differences(from other: SyncPayload?) -> Int {
        guard let other else { return count }
        func changed<Value>(_ mine: [SyncRecord<Value>], _ theirs: [SyncRecord<Value>]) -> Int {
            let known = Dictionary(theirs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            return mine.count { known[$0.id] != $0 }
        }
        return changed(savedArticles, other.savedArticles) + changed(readHistory, other.readHistory) + changed(readMarks, other.readMarks)
            + changed(customSources, other.customSources) + changed(smartFolders, other.smartFolders)
            + changed(alerts, other.alerts) + changed(settings, other.settings)
    }

    public var count: Int {
        savedArticles.count + readHistory.count + readMarks.count + customSources.count + smartFolders.count + alerts.count + settings.count
    }

    // MARK: File

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    private struct Header: Decodable { let formatVersion: Int }

    /// Throws instead of returning a partial payload: a file that cannot be read completely must
    /// never be merged over, let alone replaced.
    public static func decode(_ data: Data) throws -> SyncPayload {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else { throw SyncError.corruptFile }
        guard header.formatVersion <= currentVersion else { throw SyncError.newerFormat }
        guard let payload = try? decoder.decode(SyncPayload.self, from: data) else { throw SyncError.corruptFile }
        return payload
    }
}

public enum SyncError: Error, Equatable, LocalizedError {
    case folderMissing
    case corruptFile
    case newerFormat
    case fileTooLarge
    case unavailable
    case writeFailed(String)
    /// Another Mac wrote between our read and our write; the service starts over.
    case changedMeanwhile

    public var errorDescription: String? {
        switch self {
        case .folderMissing: "Folderul de sincronizare nu mai este disponibil. Alege-l din nou."
        case .corruptFile: "Fișierul NewsRO-Sync.json nu poate fi citit și a fost lăsat neatins. Mută-l din folder ca să fie creat unul nou."
        case .newerFormat: "Fișierul a fost scris de o versiune mai nouă de \(Brand.name). Actualizează aplicația pe acest Mac."
        case .fileTooLarge: "Fișierul NewsRO-Sync.json este neobișnuit de mare și a fost lăsat neatins."
        case .unavailable: "Fișierul nu a putut fi descărcat acum (iCloud offline?). Se reîncearcă la următoarea sincronizare."
        case .writeFailed(let reason): "Fișierul nu a putut fi scris: \(reason)"
        case .changedMeanwhile: "Un alt Mac scrie chiar acum în folder. Încearcă din nou peste câteva secunde."
        }
    }
}
