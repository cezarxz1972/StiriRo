import StiriCore
import SwiftUI

/// Renders extracted article blocks with comfortable editorial typography.
struct ReaderBlocksView: View {
    let blocks: [ArticleBlock]
    let scale: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 16 * scale) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                ReaderBlock(block: block, scale: scale)
            }
        }
        .textSelection(.enabled)
    }
}

private struct ReaderBlock: View {
    let block: ArticleBlock
    let scale: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch block {
            case .paragraph(let text):
                Text(text)
                    .font(.system(size: 18 * scale))
                    .lineSpacing(6 * scale)
            case .heading(let text):
                Text(text)
                    .displayFont(size: 22 * scale, weight: .bold)
                    .padding(.top, 6)
                    .accessibilityAddTraits(.isHeader)
            case .quote(let text):
                HStack(alignment: .top, spacing: 12) {
                    Capsule().fill(Theme.accent).frame(width: 3)
                    Text(text)
                        .font(.system(size: 19 * scale, weight: .medium, design: .serif))
                        .italic()
                        .foregroundStyle(.secondary)
                }
            case .listItem(let text):
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("•").foregroundStyle(Theme.accent)
                    Text(text).font(.system(size: 18 * scale))
                }
            case .image(let url, let caption):
                VStack(alignment: .leading, spacing: 6) {
                    RemoteImage(url: url)
                        .aspectRatio(16 / 10, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 10))
                    if let caption {
                        Text(caption).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Photo gallery found in the article.
struct ReaderGallery: View {
    let urls: [URL]
    let source: NewsSource

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Galerie foto")
                .font(.title3.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
                ForEach(urls.prefix(12), id: \.self) { url in
                    RemoteImage(url: url, source: source)
                        .aspectRatio(4 / 3, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 10))
                }
            }
        }
    }
}
