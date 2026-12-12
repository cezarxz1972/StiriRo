import Foundation
import SwiftSoup

/// Helpers to turn feed HTML snippets into plain text.
public enum HTMLText {
    /// Strips tags, decodes entities (e.g. `&acirc;` in Observator's CDATA) and collapses whitespace.
    public static func plainText(_ html: String) -> String {
        var text = html
        if text.contains("<") {
            text = text.replacing(/<[^>]*>/, with: " ")
        }
        if text.contains("&") {
            text = (try? Entities.unescape(text)) ?? text
        }
        return collapseWhitespace(text)
    }

    public static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
