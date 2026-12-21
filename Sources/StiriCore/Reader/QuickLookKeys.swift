import Foundation

/// Keyboard handling of Finder-style Quick Look on article lists (Latest, search results,
/// Salvate, Istoric): pure decisions, so the guard that keeps typing safe is tested.
public enum QuickLookKeys {
    public enum Key: Equatable, Sendable {
        case up, down, space, enter, escape
        case character(Character)
    }

    public enum Action: Equatable, Sendable {
        case moveUp, moveDown, togglePreview, open, save, close
    }

    /// The action for a key press, or nil to let it through untouched.
    ///
    /// Nothing is ever taken while a text input has focus (Caută, ⌘F, Ediție pe dată, list
    /// filters, any `TextField`) or with ⌘ / ⌃ / ⌥ held (menu shortcuts keep working).
    /// `S` (save) and `Esc` act only while the preview is open; `Esc` otherwise keeps its usual
    /// meaning (leave search, end a selection).
    public static func action(for key: Key, previewOpen: Bool, textInputFocused: Bool, hasCommandModifiers: Bool) -> Action? {
        guard !textInputFocused, !hasCommandModifiers else { return nil }
        switch key {
        case .up: return .moveUp
        case .down: return .moveDown
        case .space: return .togglePreview
        case .enter: return .open
        case .escape: return previewOpen ? .close : nil
        case .character(let character):
            switch character.lowercased() {
            case "k": return .moveUp
            case "j": return .moveDown
            case "s": return previewOpen ? .save : nil
            default: return nil
            }
        }
    }

    /// The row selected after ↑ / ↓ (or K / J): clamped at both ends like Finder; with nothing
    /// selected yet, ↓ selects the first row and ↑ the last. Nil only for an empty list.
    public static func move<ID: Hashable>(from current: ID?, in ids: [ID], by delta: Int) -> ID? {
        guard !ids.isEmpty else { return nil }
        guard let current, let position = ids.firstIndex(of: current) else {
            return delta >= 0 ? ids.first : ids.last
        }
        return ids[min(max(position + delta, 0), ids.count - 1)]
    }
}

/// What the Quick Look panel shows under the lead: the first paragraphs of the body.
public enum QuickLookExcerpt {
    /// The first `count` body paragraphs, skipping one that repeats the lead (outlets often
    /// print the summary again as the first paragraph) and one-line fragments.
    public static func paragraphs(_ blocks: [ArticleBlock], lead: String?, count: Int = 2) -> [String] {
        let leadKey = lead.map(RomanianText.normalize) ?? ""
        var found: [String] = []
        for block in blocks {
            guard case .paragraph(let text) = block else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 25 else { continue }
            if !leadKey.isEmpty, RomanianText.normalize(trimmed) == leadKey { continue }
            found.append(trimmed)
            if found.count == count { break }
        }
        return found
    }
}
