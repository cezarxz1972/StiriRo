import Foundation

/// Strips clickbait prefixes and media tags from headlines and summaries for the briefing
/// and citations ("VIDEO | BREAKING NEWS: Guvernul…" → "Guvernul…").
public enum HeadlineCleaner {
    /// Leading tags removed repeatedly when followed by ":", "|", "/", "-", "–" or "!".
    static let prefixTags = [
        "breaking news", "breaking", "ultima ora", "ultima oră", "update", "live", "live text", "live video",
        "video", "foto", "foto video", "video foto", "exclusiv", "surpriza", "surpriză", "socant", "șocant",
        "incredibil", "alerta", "alertă", "oficial", "atentie", "atenție", "doc", "audio", "galerie foto",
    ]

    public static func clean(_ text: String) -> String {
        var result = collapse(text)
        // Bracketed media tags anywhere: "(VIDEO)", "[FOTO]", "(UPDATE)".
        for tag in ["video", "foto", "foto/video", "video/foto", "foto video", "update", "live", "audio", "galerie foto", "doc"] {
            for (open, close) in [("(", ")"), ("[", "]")] {
                while let range = result.range(of: open + tag + close, options: [.caseInsensitive, .diacriticInsensitive]) {
                    result.replaceSubrange(range, with: " ")
                }
            }
        }
        result = collapse(result)
        var changed = true
        while changed {
            changed = false
            for tag in prefixTags {
                guard result.count > tag.count,
                      result.range(of: tag, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil else { continue }
                let rest = result.dropFirst(tag.count).drop(while: { $0 == " " })
                guard let separator = rest.first, ":|/-–—!".contains(separator) else { continue }
                let remainder = rest.dropFirst().trimmingCharacters(in: .whitespaces)
                guard !remainder.isEmpty else { continue }
                result = remainder
                changed = true
            }
            // Bare all-caps media tags with no separator: "VIDEO Ce s-a întâmplat…".
            for tag in ["VIDEO", "FOTO", "LIVE", "UPDATE", "BREAKING", "INTERVIU", "EXCLUSIV", "ULTIMA ORĂ", "ANALIZĂ", "OPINIE"]
            where result.hasPrefix(tag + " ") {
                result = String(result.dropFirst(tag.count + 1))
                changed = true
            }
        }
        if let first = result.first, first.isLowercase { result = first.uppercased() + result.dropFirst() }
        return result
    }

    /// Trims and collapses runs of whitespace (including non-breaking spaces) to one space.
    public static func collapse(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0 == "\u{00A0}" }).joined(separator: " ")
    }

    /// The first one or two sentences of `text`, at most `limit` characters (cut on a word).
    public static func briefSummary(_ text: String, limit: Int = 240) -> String {
        let cleaned = clean(text)
        guard !cleaned.isEmpty else { return "" }
        var sentences: [String] = []
        var current = ""
        let characters = Array(cleaned)
        for (index, character) in characters.enumerated() {
            current.append(character)
            // A sentence ends at . ! ? followed by the end, or by a space and an uppercase letter,
            // digit or quote: "1.700", "2.000 de euro" and "dr. ionescu" stay in one sentence.
            guard ".!?…".contains(character) else { continue }
            let isEnd: Bool
            if index + 1 >= characters.count {
                isEnd = true
            } else if characters[index + 1] == " ", index + 2 < characters.count {
                let next = characters[index + 2]
                isEnd = next.isUppercase || next.isNumber || "„\"«(".contains(next)
            } else {
                isEnd = false
            }
            if isEnd {
                sentences.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                if sentences.count == 2 { break }
            }
        }
        if sentences.isEmpty { sentences = [current.trimmingCharacters(in: .whitespaces)] }
        var summary = sentences[0]
        if sentences.count > 1, summary.count + sentences[1].count + 1 <= limit { summary += " " + sentences[1] }
        if summary.count > limit {
            let cut = summary.prefix(limit)
            let words = cut.split(separator: " ").dropLast()
            summary = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ",;:–- ")) + "…"
        }
        return summary
    }
}
