import Foundation

/// Decides whether a headline or summary seen again on the same canonical URL was meaningfully
/// edited by the outlet ("UPDATE", new numbers, new wording), ignoring feed noise: whitespace,
/// HTML entities, smart vs straight quotes, punctuation, casing and diacritics.
public enum RevisionDetector {
    /// Comparison key: entities decoded, diacritics and case folded, then only letters and
    /// digits kept, so spacing and punctuation never count as an edit.
    public static func key(_ text: String) -> String {
        let plain = HTMLText.plainText(text)
        var result = ""
        result.reserveCapacity(plain.utf8.count)
        for character in RomanianText.normalize(plain) where character.isLetter || character.isNumber {
            result.append(character)
        }
        return result
    }

    /// Whether `new` is a different headline than `old` (any real word or number change).
    public static func isMeaningfulTitleChange(from old: String, to new: String) -> Bool {
        let oldKey = key(old), newKey = key(new)
        return !oldKey.isEmpty && !newKey.isEmpty && oldKey != newKey
    }

    /// Whether `new` is a substantially revised summary: both present, not merely a shorter or
    /// longer cut of the same text (feeds and listing pages truncate excerpts at different
    /// lengths), and with several new words or a large share of the wording replaced.
    public static func isMeaningfulSummaryChange(from old: String, to new: String) -> Bool {
        let oldKey = key(stripEllipsis(old)), newKey = key(stripEllipsis(new))
        guard !oldKey.isEmpty, !newKey.isEmpty, oldKey != newKey else { return false }
        if oldKey.hasPrefix(newKey) || newKey.hasPrefix(oldKey) { return false }
        let oldWords = words(old), newWords = words(new)
        guard !oldWords.isEmpty, !newWords.isEmpty else { return false }
        let added = newWords.subtracting(oldWords).count
        let overlap = Double(newWords.intersection(oldWords).count) / Double(newWords.union(oldWords).count)
        return added >= 5 || (added >= 2 && overlap < 0.6)
    }

    /// Normalized words (diacritics and case folded) of a text.
    static func words(_ text: String) -> Set<String> {
        Set(RomanianText.normalize(HTMLText.plainText(text)).split(separator: " ").map(String.init))
    }

    /// Drops trailing "…", "...", "[…]" and "[...]" that mark a truncated excerpt.
    static func stripEllipsis(_ text: String) -> String {
        var trimmed = HTMLText.plainText(text)
        for marker in ["[…]", "[...]", "…", "..."] where trimmed.hasSuffix(marker) {
            trimmed = String(trimmed.dropLast(marker.count)).trimmingCharacters(in: .whitespaces)
        }
        return trimmed
    }
}
