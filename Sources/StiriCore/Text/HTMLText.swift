import Foundation
import SwiftSoup

/// Helpers to turn feed HTML snippets into plain text.
public enum HTMLText {
    /// Strips tags, decodes entities (e.g. `&acirc;` in Observator's CDATA) and collapses whitespace.
    /// Kanal D and Observator encode some teasers twice (`c&amp;acirc;t`): those are decoded twice.
    public static func plainText(_ html: String) -> String {
        let text = decoded(html)
        return collapseWhitespace(hasEntity(text) ? decoded(text) : text)
    }

    /// A named or numeric character reference is still in the text ("R&D" or "a & b;" is not one).
    static func hasEntity(_ text: String) -> Bool {
        text.contains("&") && text.contains(/&(?:[A-Za-z]{2,8}|#\d{2,6}|#x[0-9A-Fa-f]{2,5});/)
    }

    private static func decoded(_ html: String) -> String {
        var text = html
        if text.contains("<") {
            text = text.replacing(/<[^>]*>/, with: " ")
        }
        if text.contains("&") {
            text = (try? Entities.unescape(text)) ?? text
        }
        return text
    }

    public static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
