import Foundation

/// Where one card of a listing page ends and the next begins.
///
/// Some cards print their date before the headline and some print none at all. Without this a card
/// took the date of its neighbour: Digi24's undated card the one above it, Agerpres' the one below.
enum CardBoundary {
    private nonisolated(unsafe) static let opening =
        /<(?:article|li)\b|<div\b[^>]*\bclass="(?:card|col-12|main-article|[^" ]*news-item)[" ]/

    /// The text from an article's link up to the next card.
    static func ownText(_ text: Substring) -> Substring {
        guard let next = text.firstMatch(of: opening) else { return text }
        return text[text.startIndex..<next.range.lowerBound]
    }

    /// Where the card holding `link` opens, within the text just before the link.
    static func start(before link: String.Index, in text: Substring) -> String.Index {
        text.matches(of: opening).last?.range.lowerBound ?? text.startIndex
    }
}
