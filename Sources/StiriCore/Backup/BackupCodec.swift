import Foundation

public enum BackupImportMode: Sendable, Hashable {
    /// Adds what is missing; nothing already here changes.
    case merge
    /// Also takes the file's settings, alert rules and source definitions. Saved articles and the
    /// reading history are still only added to, never deleted.
    case replaceSettings
}

public enum BackupError: Error, Equatable, LocalizedError {
    case tooLarge
    case notJSON
    case notNewsRo
    case newerVersion(Int)
    case damaged(String)
    case database

    public var errorDescription: String? {
        switch self {
        case .tooLarge: "Fișierul este prea mare pentru un backup NewsRO."
        case .notJSON: "Fișierul nu este un document JSON valid."
        case .notNewsRo: "Fișierul nu este un backup NewsRO."
        case .newerVersion(let version): "Backupul este făcut cu o versiune mai nouă a aplicației (format \(version)). Actualizează NewsRo și încearcă din nou."
        case .damaged(let detail): "Backupul este deteriorat: \(detail)."
        case .database: "Datele nu au putut fi scrise în baza locală. Nu s-a modificat nimic."
        }
    }
}

/// Reads and writes backup files. Decoding checks the whole file first and touches nothing.
public enum BackupCodec {
    public static let maxBytes = 100 * 1024 * 1024

    /// "NewsRO-Backup-2026-12-20.json".
    public static func fileName(for date: Date) -> String {
        let day = CalendarDay(containing: date)
        return String(format: "NewsRO-Backup-%04d-%02d-%02d.json", day.year, day.month, day.day)
    }

    public static func encode(_ backup: NewsBackup) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        return try encoder.encode(backup)
    }

    public static func decode(_ data: Data) throws -> NewsBackup {
        guard data.count <= maxBytes else { throw BackupError.tooLarge }
        // Some Windows editors add a byte-order mark.
        let data = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
        guard let object = try? JSONSerialization.jsonObject(with: data) else { throw BackupError.notJSON }
        guard let root = object as? [String: Any], root["app"] as? String == NewsBackup.appID, let version = root["schemaVersion"] as? Int else {
            throw BackupError.notNewsRo
        }
        guard version <= NewsBackup.currentSchemaVersion else { throw BackupError.newerVersion(version) }
        guard version >= 1 else { throw BackupError.damaged("versiune de format necunoscută") }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            guard let date = date(try container.decode(String.self)) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "dată invalidă")
            }
            return date
        }
        let backup: NewsBackup
        do {
            backup = try decoder.decode(NewsBackup.self, from: data)
        } catch let error as DecodingError {
            throw BackupError.damaged(describe(error))
        }
        if let bad = backup.customSources.first(where: { !$0.isValid }) { throw BackupError.damaged("sursa „\(bad.name)” nu este validă") }
        if let bad = backup.savedArticles.first(where: { !$0.isValid }) { throw BackupError.damaged("articolul „\(bad.title)” nu este valid") }
        return backup
    }

    static func isWeb(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased()) && url.host()?.isEmpty == false
    }

    /// ISO 8601 with any number of fraction digits (.NET and Rust write up to nine).
    static func date(_ text: String) -> Date? {
        guard let dot = text.firstIndex(of: ".") else { return try? Date(text, strategy: .iso8601) }
        let digits = text[text.index(after: dot)...].prefix { $0.isASCII && $0.isNumber }
        guard let fraction = Double("0." + digits), let whole = try? Date(text[..<dot] + text[digits.endIndex...], strategy: .iso8601) else { return nil }
        return whole.addingTimeInterval(fraction)
    }

    private static func describe(_ error: DecodingError) -> String {
        func path(_ context: DecodingError.Context, _ key: String? = nil) -> String {
            let parts = context.codingPath.map { $0.intValue.map { "[\($0 + 1)]" } ?? $0.stringValue } + (key.map { [$0] } ?? [])
            return parts.joined(separator: ".").replacing(".[", with: "[")
        }
        return switch error {
        case .keyNotFound(let key, let context): "lipsește câmpul „\(path(context, key.stringValue))”"
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context): "câmpul „\(path(context))” nu este valid"
        @unknown default: "structură necunoscută"
        }
    }
}

extension NewsBackup {
    /// "14 articole salvate, 3 surse custom, 6 cuvinte-cheie alerte, 820 de articole citite, setări".
    public var contents: String {
        func count(_ n: Int, _ one: String, _ many: String) -> String? {
            switch n {
            case 0: nil
            case 1: one
            case _ where n % 100 >= 20 || n % 100 == 0: "\(n) de \(many)"
            default: "\(n) \(many)"
            }
        }
        return [count(savedArticles.count, "un articol salvat", "articole salvate"),
                count(customSources.count, "o sursă custom", "surse custom"),
                count(smartFolders?.count ?? 0, "un dosar inteligent", "dosare inteligente"),
                count(alerts.keywords.count, "un cuvânt-cheie alerte", "cuvinte-cheie alerte"),
                count(readHistory.count, "un articol citit", "articole citite"),
                "setări"].compactMap(\.self).joined(separator: ", ")
    }
}
