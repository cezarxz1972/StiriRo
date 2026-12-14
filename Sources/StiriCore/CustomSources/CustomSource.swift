import Foundation
import Synchronization

/// A user-added RSS / Atom source (Settings › Surse RSS personalizate), persisted in the
/// `custom_sources` table. Its articles carry `NewsSource(rawValue: id)`.
public struct CustomSource: Codable, Hashable, Sendable, Identifiable {
    /// `custom:<slug>`, e.g. `custom:g4media-ro`; stable for the life of the source.
    public var id: String
    /// Editable display name.
    public var name: String
    /// Canonical RSS / Atom URL.
    public var feedURL: URL
    /// Homepage.
    public var siteURL: URL
    /// Remote logo / icon the cached file was made from.
    public var logoURL: URL?
    /// File name inside the protected `CustomLogos/` directory.
    public var logoFilename: String?
    /// Brand accent "#RRGGBB" (from the logo, or a deterministic palette colour).
    public var accentHex: String
    /// WordPress REST (`/wp-json/wp/v2/posts`) answers: live search, author and date archives.
    public var isWordPress: Bool
    public var isEnabled: Bool
    public var addedAt: Date

    public init(id: String, name: String, feedURL: URL, siteURL: URL, logoURL: URL? = nil, logoFilename: String? = nil,
                accentHex: String? = nil, isWordPress: Bool = false, isEnabled: Bool = true, addedAt: Date = .now) {
        self.id = id
        self.name = name
        self.feedURL = feedURL
        self.siteURL = siteURL
        self.logoURL = logoURL
        self.logoFilename = logoFilename
        self.accentHex = accentHex ?? Self.hexString(Self.defaultAccent(forID: id))
        self.isWordPress = isWordPress
        self.isEnabled = isEnabled
        self.addedAt = addedAt
    }

    public var source: NewsSource { NewsSource(rawValue: id) ?? .digi24 }

    // MARK: Ids

    public static let idPrefix = "custom:"

    public static func isCustomID(_ raw: String) -> Bool {
        raw.hasPrefix(idPrefix) && raw.count > idPrefix.count && raw.count <= 80
            && raw.dropFirst(idPrefix.count).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// `custom:g4media-ro` from `https://www.g4media.ro/feed`; a numeric suffix avoids collisions.
    public static func makeID(siteURL: URL, existing: Set<String>) -> String {
        var host = (siteURL.host() ?? "sursa").lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let folded = host.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        var slug = String(folded.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        while slug.contains("--") { slug = slug.replacing("--", with: "-") }
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if slug.isEmpty { slug = "sursa" }
        slug = String(slug.prefix(60))
        var candidate = idPrefix + slug
        var counter = 2
        while existing.contains(candidate) {
            candidate = idPrefix + slug + "-\(counter)"
            counter += 1
        }
        return candidate
    }

    /// Name for an id whose definition is gone (rows kept after the source was removed).
    public static func fallbackName(forID id: String) -> String {
        let slug = id.hasPrefix(idPrefix) ? String(id.dropFirst(idPrefix.count)) : id
        let parts = slug.split(separator: "-")
        guard parts.count > 1, let last = parts.last, ["ro", "com", "net", "org", "eu", "md", "info"].contains(String(last)) else {
            return slug
        }
        return parts.dropLast().joined(separator: "-") + "." + last
    }

    // MARK: Colours

    /// Clean, saturated brand-like colours for sources whose logo gave none.
    static let palette: [UInt32] = [0x2F6FD6, 0xC0392B, 0x16A085, 0x8E44AD, 0xD35400, 0x2C3E50, 0x1E8449, 0xB7950B, 0x6C3483, 0x117A65]

    /// Deterministic palette colour for an id (stable across launches: FNV-1a, not `hashValue`).
    public static func defaultAccent(forID id: String) -> UInt32 {
        var hash: UInt32 = 2_166_136_261
        for byte in id.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return palette[Int(hash % UInt32(palette.count))]
    }

    public static func hexValue(_ string: String?) -> UInt32? {
        guard var text = string?.trimmingCharacters(in: .whitespaces) else { return nil }
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6 else { return nil }
        return UInt32(text, radix: 16)
    }

    public static func hexString(_ value: UInt32) -> String {
        "#" + String(format: "%06X", value & 0xFFFFFF)
    }

    /// "G4Media.ro" → "G4", "Euronews România" → "ER", "spotmedia.ro" → "SP".
    public static func monogram(for name: String) -> String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).filter { !["ro", "com", "www"].contains($0.lowercased()) }
        if words.count >= 2, let a = words[0].first, let b = words[1].first, words[1].first?.isUppercase == true {
            return String([a, b]).uppercased()
        }
        guard let first = words.first else { return "?" }
        return String(first.prefix(2)).uppercased()
    }
}

/// Process-wide lookup of custom source definitions, so `NewsSource` (a plain value) can answer
/// its name, feed and homepage anywhere, from any isolation domain. Updated by the app when
/// sources are loaded, added, edited or removed.
public final class CustomSourceRegistry: Sendable {
    public static let shared = CustomSourceRegistry()

    private let state = Mutex<[String: CustomSource]>([:])

    public init() {}

    public func replaceAll(_ sources: [CustomSource]) {
        state.withLock { $0 = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b }) }
    }

    public func upsert(_ source: CustomSource) {
        state.withLock { $0[source.id] = source }
    }

    public func remove(id: String) {
        _ = state.withLock { $0.removeValue(forKey: id) }
    }

    public func definition(for id: String) -> CustomSource? {
        state.withLock { $0[id] }
    }

    /// Every definition, oldest first.
    public var all: [CustomSource] {
        state.withLock { Array($0.values) }.sorted { ($0.addedAt, $0.id) < ($1.addedAt, $1.id) }
    }

    public var enabledSources: [NewsSource] {
        all.filter(\.isEnabled).compactMap { NewsSource(rawValue: $0.id) }
    }
}
