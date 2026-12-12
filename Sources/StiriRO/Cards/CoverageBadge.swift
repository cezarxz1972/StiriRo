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
                HStack(spacing: 4) {
                    HStack(spacing: -3) {
                        ForEach(story.sources) { source in
                            SourceMark(source: source, size: 16)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 4).stroke(Theme.card, lineWidth: 1.5)
                                }
                        }
                    }
                    ViewThatFits(in: .horizontal) {
                        Text("Acoperit de \(story.sourceCount) surse")
                        Text("\(story.sourceCount) surse")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .lineLimit(1)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Theme.accent.opacity(0.12), in: .capsule)
            }
            .buttonStyle(.plain)
            .help("Compară relatările")
            .popover(isPresented: isPresentedState.projectedValue, arrowEdge: .bottom) {
                CoverageList(story: story) { article in
                    isPresented = false
                    model.open(article)
                }
            }
        }
    }
}

/// Every outlet's take on the same story.
struct CoverageList: View {
    let story: RankedStory
    let onSelect: (Article) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Acoperit de \(story.sourceCount) surse")
                .font(.headline)
                .foregroundStyle(Theme.accent)
            ForEach(story.allArticles) { article in
                Button {
                    onSelect(article)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            SourceWordmark(source: article.source, size: 11)
                            Spacer()
                            Text(RomanianDate.relative(article.publishedAt))
                                .font(.caption)
                                .foregroundStyle(.secondary)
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
