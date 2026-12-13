import Foundation

/// Cleans byline strings into a person's (or desk's) name.
///
/// "De Ion Popescu" → "Ion Popescu", "Autor: Ana Ionescu" → "Ana Ionescu",
/// "  Redactor:   Maria  Pop " → "Maria Pop". Rejects URLs, e-mails, dates and long sentences.
public enum AuthorNormalizer {
    private static let prefixes = [
        "scris de", "articol de", "autor:", "autori:", "autorul:", "autor", "redactor:", "redactor",
        "editor:", "de către", "de catre", "by", "de", "text:", "text de", "foto:", "sursa:",
    ]

    public static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var name = HTMLText.plainText(raw)
        guard !name.isEmpty else { return nil }
        var changed = true
        while changed {
            changed = false
            let lower = name.lowercased()
            for prefix in prefixes where lower.hasPrefix(prefix) {
                let rest = name.dropFirst(prefix.count)
                // A word prefix must be followed by a separator ("De Ion", not "Decebal").
                guard prefix.hasSuffix(":") || rest.first.map({ $0 == " " || $0 == ":" }) == true else { continue }
                name = String(rest).trimmingCharacters(in: CharacterSet(charactersIn: " :-–—|,").union(.whitespaces))
                changed = true
                break
            }
        }
        // Drop trailing "| 12.12.2026" style noise and the "Publicat..." tail some sites append.
        if let cut = name.firstIndex(where: { $0 == "|" || $0 == "•" }) { name = String(name[..<cut]) }
        if let range = name.range(of: " publicat", options: .caseInsensitive) { name = String(name[..<range.lowerBound]) }
        name = HTMLText.collapseWhitespace(name.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:-–—").union(.whitespaces)))
        guard name.count >= 2, name.count <= 80 else { return nil }
        let lower = name.lowercased()
        // A bare prefix word ("De", "Autor") is not a name.
        if prefixes.contains(where: { $0.trimmingCharacters(in: CharacterSet(charactersIn: ":")) == lower }) { return nil }
        if lower.contains("http") || lower.contains("www.") || lower.contains("@") { return nil }
        if name.split(separator: " ").count > 8 { return nil }
        if name.allSatisfy({ $0.isNumber || $0.isPunctuation || $0.isWhitespace }) { return nil }
        return name
    }

    /// True for editorial-desk bylines ("Redacția Digi24", "Agerpres", "HotNews.ro").
    public static func isDesk(_ name: String) -> Bool {
        let folded = RomanianText.normalize(name)
        let deskWords = ["redactia", "redactie", "agerpres", "digi24", "hotnews", "observator", "kanal d", "stirile protv", "protv", "desk"]
        return deskWords.contains { folded.contains($0) }
    }

    /// Prefers a named journalist over a desk byline; falls back to the desk.
    public static func best(_ candidates: [String?]) -> String? {
        let names = candidates.compactMap(normalize)
        return names.first { !isDesk($0) } ?? names.first
    }
}
