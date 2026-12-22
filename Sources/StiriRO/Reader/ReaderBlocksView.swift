import StiriCore
import SwiftUI

/// Renders extracted article blocks with comfortable editorial typography. With an active find
/// (⌘F), matches are highlighted through `AttributedString` only: image and video views keep
/// their identity, so finding text never reloads an image or resets a player.
struct ReaderBlocksView: View {
    let blocks: [ArticleBlock]
    let scale: Double
    var find: ReaderFindModel?

    private struct Item: Identifiable {
        /// The find bar scrolls to a block by this id, also when it is not on screen yet.
        let id: String
        let index: Int
        let block: ArticleBlock
    }

    var body: some View {
        let items = blocks.enumerated().map { Item(id: ReaderFindModel.scrollID(.block($0)), index: $0, block: $1) }
        // Lazy: text and pictures further down are laid out and decoded when the reader gets there.
        LazyVStack(alignment: .leading, spacing: 16 * scale) {
            ForEach(items) { item in
                ReaderBlock(block: item.block, scale: scale, index: item.index, find: find)
            }
        }
        .textSelection(.enabled)
    }
}

private struct ReaderBlock: View {
    let block: ArticleBlock
    let scale: Double
    var index = 0
    var find: ReaderFindModel?

    /// Plain text, or highlighted when this block has find matches.
    private func styled(_ text: String) -> Text {
        guard let find, find.bySegment[.block(index)] != nil else { return Text(text) }
        return Text(find.attributed(text, segment: .block(index)))
    }

    private var parts: ReaderPartText { ReaderPartText(block: block, index: index, find: find) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch block {
            case .paragraph(let text):
                styled(text)
                    .font(.system(size: 18 * scale))
                    .lineSpacing(6 * scale)
            case .heading(let text):
                styled(text)
                    .displayFont(size: 22 * scale, weight: .bold)
                    .padding(.top, 6)
                    .accessibilityAddTraits(.isHeader)
            case .quote(let text):
                HStack(alignment: .top, spacing: 12) {
                    Capsule().fill(Theme.accent).frame(width: 3)
                    styled(text)
                        .font(.system(size: 19 * scale, weight: .medium, design: .serif))
                        .italic()
                        .foregroundStyle(.secondary)
                }
            case .listItem(let text):
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    // "1. Norvegia 6 puncte" already carries its own marker.
                    if !text.contains(/^\d{1,2}[.)]\s/) { Text("•").foregroundStyle(Theme.accent) }
                    styled(text).font(.system(size: 18 * scale))
                }
            case .image(let url, let caption):
                VStack(alignment: .leading, spacing: 6) {
                    RemoteImage(url: url)
                        .aspectRatio(16 / 10, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: Theme.innerRadius))
                    if let caption {
                        styled(caption).font(.caption).foregroundStyle(.secondary)
                    }
                }
            case .table(let headers, let rows):
                ReaderTable(headers: headers, rows: rows, text: parts, scale: scale)
            case .callout(let title, let lines):
                ReaderCallout(title: title, lines: lines, text: parts, scale: scale)
            case .embedCard(let platform, let title, let excerpt, let url):
                ReaderEmbedCard(platform: platform, title: title, excerpt: excerpt, url: url, text: parts, scale: scale)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Photo gallery of the article: only pictures that are not already shown in the text.
struct ReaderGallery: View {
    let urls: [URL]
    let source: NewsSource

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Galerie foto")
                .font(.title3.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
                ForEach(urls.prefix(24), id: \.self) { url in
                    RemoteImage(url: url, source: source)
                        .aspectRatio(4 / 3, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: Theme.innerRadius))
                }
            }
        }
    }
}
