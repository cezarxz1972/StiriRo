import Foundation

/// A piece of cleaned article content, rendered natively by the reader.
public enum ArticleBlock: Hashable, Codable, Sendable {
    case paragraph(String)
    case heading(String)
    case quote(String)
    case listItem(String)
    case image(URL, caption: String?)
    /// A data table. `headers` is empty when the page marks none; every row has the same width.
    case table(headers: [String], rows: [[String]])
    /// An official data / info box set apart from the running text.
    case callout(title: String?, lines: [String])
    /// A social post or external clip, shown as a static card: no web view, no tracking script.
    case embedCard(platform: EmbedPlatform, title: String, excerpt: String, url: URL)

    /// Every readable string of the block in display order. The find bar, the clean-text copy
    /// and the word count all read this, so a table cell is searchable like any paragraph.
    public var textParts: [String] {
        switch self {
        case .paragraph(let text), .heading(let text), .quote(let text), .listItem(let text): [text]
        case .image(_, let caption): caption.map { [$0] } ?? []
        case .table(let headers, let rows): headers + rows.flatMap(\.self)
        case .callout(let title, let lines): (title.map { [$0] } ?? []) + lines
        case .embedCard(_, let title, let excerpt, _): [title, excerpt]
        }
    }

    public var wordCount: Int {
        if case .image = self { return 0 }
        return textParts.reduce(0) { $0 + $1.split(whereSeparator: \.isWhitespace).count }
    }
}

/// Where an embedded post or clip lives.
public enum EmbedPlatform: String, Hashable, Codable, Sendable, CaseIterable {
    case youtube, facebook, x, instagram, tiktok

    public var displayName: String {
        switch self {
        case .youtube: "YouTube"
        case .facebook: "Facebook"
        case .x: "X (Twitter)"
        case .instagram: "Instagram"
        case .tiktok: "TikTok"
        }
    }
}
