import StiriCore
import SwiftUI

/// Text of a block made of several parts (table cells, callout lines), with the find matches of
/// the whole block mapped back onto each part by character offset.
struct ReaderPartText {
    let parts: [AttributedString]

    @MainActor
    init(block: ArticleBlock, index: Int, find: ReaderFindModel?) {
        let texts = block.textParts
        guard let find, find.bySegment[.block(index)] != nil else {
            parts = texts.map { AttributedString($0) }
            return
        }
        let joined = find.attributed(texts.joined(separator: ArticleTextFinder.partSeparator), segment: .block(index))
        let characters = joined.characters
        var cursor = characters.startIndex
        parts = texts.map { text in
            let end = characters.index(cursor, offsetBy: text.count, limitedBy: characters.endIndex) ?? characters.endIndex
            let part = AttributedString(joined[cursor..<end])
            cursor = characters.index(end, offsetBy: 1, limitedBy: characters.endIndex) ?? characters.endIndex
            return part
        }
    }

    subscript(index: Int) -> Text {
        parts.indices.contains(index) ? Text(parts[index]) : Text("")
    }
}

/// A data table: scrolls sideways when it is wider than the column, never squeezes its cells.
struct ReaderTable: View {
    let headers: [String]
    let rows: [[String]]
    let text: ReaderPartText
    let scale: Double

    private var columnCount: Int { rows.first?.count ?? headers.count }

    /// Columns of figures read best right-aligned.
    private func alignment(_ column: Int) -> HorizontalAlignment {
        let values = rows.compactMap { $0.indices.contains(column) ? $0[column] : nil }.filter { !$0.isEmpty }
        guard !values.isEmpty else { return .leading }
        let numeric = values.count { $0.contains(/^[+\-−#]?\d[\d.,\s:\/]*\s*(?:%|lei|euro|€|\$)?$/) }
        return numeric * 5 >= values.count * 4 ? .trailing : .leading
    }

    private func cellAlignment(_ column: Int) -> Alignment {
        alignment(column) == .trailing ? .trailing : .leading
    }

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                if !headers.isEmpty {
                    GridRow {
                        ForEach(0..<columnCount, id: \.self) { column in
                            cell(text[column], column: column)
                                .fontWeight(.semibold)
                        }
                    }
                    .background(.quaternary.opacity(0.6))
                    Divider().gridCellUnsizedAxes(.horizontal)
                }
                ForEach(rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(0..<columnCount, id: \.self) { column in
                            cell(text[headers.count + row * columnCount + column], column: column)
                        }
                    }
                    .background(row.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03))
                    if row < rows.count - 1 { Divider().gridCellUnsizedAxes(.horizontal) }
                }
            }
            .font(.system(size: 14 * scale))
            .monospacedDigit()
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .background(Theme.card)
        .clipShape(.rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardBorder, lineWidth: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tabel cu \(rows.count) rânduri și \(columnCount) coloane")
    }

    private func cell(_ text: Text, column: Int) -> some View {
        text
            .multilineTextAlignment(alignment(column) == .trailing ? .trailing : .leading)
            .frame(minWidth: 44, maxWidth: 260, alignment: cellAlignment(column))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment(column) == .trailing ? .topTrailing : .topLeading)
            .gridColumnAlignment(alignment(column))
    }
}

/// An official data / info box.
struct ReaderCallout: View {
    let title: String?
    let lines: [String]
    let text: ReaderPartText
    let scale: Double

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 17 * scale))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6 * scale) {
                if title != nil { text[0].font(.system(size: 16 * scale, weight: .semibold)) }
                ForEach(lines.indices, id: \.self) { index in
                    text[index + (title == nil ? 0 : 1)]
                        .font(.system(size: 15 * scale))
                        .lineSpacing(3 * scale)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Theme.card, in: .rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardBorder, lineWidth: 1) }
        .accessibilityElement(children: .contain)
    }
}

/// A social post or external clip: badge, author, quoted text and one button that opens it in
/// the browser. Static on purpose; nothing is loaded from the platform.
struct ReaderEmbedCard: View {
    let platform: EmbedPlatform
    let title: String
    let excerpt: String
    let url: URL
    let text: ReaderPartText
    let scale: Double

    @Environment(\.openURL) private var openURL

    private var symbol: String {
        switch platform {
        case .youtube: "play.rectangle.fill"
        case .tiktok: "music.note"
        case .instagram: "camera.fill"
        case .facebook: "person.2.fill"
        case .x: "quote.bubble.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(platform.displayName, systemImage: symbol)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.quaternary, in: .capsule)
                text[0]
                    .font(.system(size: 14 * scale, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            if !excerpt.isEmpty {
                text[1]
                    .font(.system(size: 16 * scale))
                    .lineSpacing(3 * scale)
                    .foregroundStyle(.primary)
            }
            Button("Deschide postarea / clipul", systemImage: "arrow.up.right.square") { openURL(url) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(url.absoluteString)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardBorder, lineWidth: 1) }
        .accessibilityElement(children: .contain)
    }
}
