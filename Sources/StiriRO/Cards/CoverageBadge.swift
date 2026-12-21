import StiriCore
import SwiftUI

/// "Acoperit de 3 surse" pill; opens a popover to compare coverage.
struct CoverageBadge: View {
    let story: RankedStory
    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let isPresentedState = State<Bool>(initialValue: false)
    private var isPresented: Bool {
        get { isPresentedState.wrappedValue }
        nonmutating set { isPresentedState.wrappedValue = newValue }
    }

    var body: some View {
        if story.sourceCount > 1 {
            Button {
                isPresented.toggle()
            } label: {
                // Gives way to the byline first: full text, short text, then the count alone.
                ViewThatFits(in: .horizontal) {
                    label(logos: true, text: "Acoperit de \(story.sourceCount) surse")
                    label(logos: true, text: "\(story.sourceCount) surse")
                    label(logos: false, text: "\(story.sourceCount) surse")
                    label(logos: false, text: "\(story.sourceCount)")
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Theme.accent.opacity(0.12), in: .capsule)
            }
            .buttonStyle(.plain)
            .help("Compară relatările: \(story.sourceCount) surse")
            .popover(isPresented: isPresentedState.projectedValue, arrowEdge: .bottom) {
                CoverageList(story: story) { article in
                    isPresented = false
                    model.open(article)
                }
                .environment(model)
            }
        }
    }
}

extension CoverageBadge {
    fileprivate func label(logos: Bool, text: String) -> some View {
        HStack(spacing: 4) {
            if logos {
                HStack(spacing: -3) {
                    ForEach(story.sources) { source in
                        SourceMark(source: source, size: 16)
                            .overlay {
                                RoundedRectangle(cornerRadius: 4).stroke(Theme.card, lineWidth: 1.5)
                            }
                    }
                }
            } else {
                Image(systemName: "square.stack.3d.up.fill").font(.caption2)
            }
            Text(text)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(Theme.accent)
        .fixedSize()
    }
}

/// Every outlet's take on the same story.
struct CoverageList: View {
    let story: RankedStory
    let onSelect: (Article) -> Void
    /// The article being read (no „Compară alături" next to it).
    var currentID: String?
    /// „Compară alături": opens a sibling outlet side by side in the split reader.
    var onCompare: ((Article) -> Void)?

    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Acoperit de \(story.sourceCount) surse")
                .font(.headline)
                .foregroundStyle(Theme.accent)
            ForEach(story.allArticles) { article in
                HStack(alignment: .top, spacing: 4) {
                    Button {
                        onSelect(article)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                SourceWordmark(source: article.source, size: 11)
                                Spacer()
                                if let age = RomanianDate.relative(model.publishedDate(for: article)) {
                                    Text(age)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(article.title)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(CoverageRowStyle())
                    if let onCompare, article.id != currentID {
                        Button("Compară alături", systemImage: "rectangle.split.2x1") { onCompare(article) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .padding(.top, 8)
                            .help("Compară alături: \(article.source.displayName) în paralel")
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 380)
    }
}

private struct CoverageRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.quaternary.opacity(configuration.isPressed ? 1 : 0.5), in: .rect(cornerRadius: 8))
    }
}
