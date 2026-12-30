import StiriCore
import SwiftUI

/// "3 surse" pill; opens a popover to compare coverage.
struct CoverageBadge: View {
    let story: RankedStory
    /// Without logos, for a footer that is short on room.
    var compact = false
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
                label(logos: !compact, text: "\(story.sourceCount) surse")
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

/// „Cine a dat primul & ce unghi are": every outlet's take on the same story, in the order they
/// published, with length, quotes and a quality label. The texts behind the numbers come from the
/// local cache or are read once, only while this list is on screen.
struct CoverageList: View {
    let story: RankedStory
    let onSelect: (Article) -> Void
    /// The article being read (no „Compară alături" next to it).
    var currentID: String?
    /// „Compară alături": opens a sibling outlet side by side in the split reader.
    var onCompare: ((Article) -> Void)?

    @Environment(AppModel.self) private var model
    private let densitiesState = State<[String: FactualDensity]>(initialValue: [:])
    private let isVisibleState = State<Bool>(initialValue: false)
    private let isLoadingState = State<Bool>(initialValue: false)

    private struct LoadKey: Equatable {
        let ids: [String]
        let isVisible: Bool
    }

    var body: some View {
        let articles = story.allArticles
        let comparison = StoryComparison(articles: articles, densities: densitiesState.wrappedValue, dates: model.exactDates(for: articles),
                                         authors: model.knownAuthors(for: articles))
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cine a dat primul & ce unghi are")
                        .font(.headline)
                        .foregroundStyle(Theme.accent)
                        .accessibilityAddTraits(.isHeader)
                    Text(comparison.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if isLoadingState.wrappedValue { Spinner(.small) }
                Button("Copiază comparația (MD)", systemImage: "doc.on.doc") { model.copyComparison(comparison) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Copiază comparația în format Markdown")
            }
            ForEach(comparison.rows) { row in
                HStack(alignment: .top, spacing: 4) {
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            onSelect(row.article)
                        } label: {
                            ComparisonRow(row: row, title: model.current(row.article).readableTitle, age: RomanianDate.relative(model.publishedDate(for: row.article)))
                        }
                        .buttonStyle(CoverageRowStyle())
                        if let author = row.author {
                            AuthorLink(name: author)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.bottom, 6)
                        }
                    }
                    if let onCompare, row.id != currentID {
                        Button("Compară alături", systemImage: "rectangle.split.2x1") { onCompare(row.article) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .padding(.top, 8)
                            .help("Compară alături: \(row.article.source.displayName) în paralel")
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 420)
        .onScrollVisibilityChange(threshold: 0.05) { isVisibleState.wrappedValue = $0 }
        .task(id: LoadKey(ids: articles.map(\.id), isVisible: isVisibleState.wrappedValue || currentID == nil)) {
            guard isVisibleState.wrappedValue || currentID == nil else { return }
            let missing = articles.filter { densitiesState.wrappedValue[$0.id] == nil }
            guard !missing.isEmpty else { return }
            isLoadingState.wrappedValue = true
            // Each row fills in as its text arrives.
            await model.loadDensities(for: missing) { id, density in
                densitiesState.wrappedValue[id] = density
            }
            isLoadingState.wrappedValue = false
        }
    }
}

private struct ComparisonRow: View {
    let row: StoryComparison.Row
    let title: String
    let age: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                SourceWordmark(source: row.article.source, size: 11)
                if row.isFirst {
                    pill("Primul", color: Theme.accent)
                } else if let lag = row.lagText {
                    Text(lag)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .help("După prima redacție")
                }
                Spacer(minLength: 0)
                Text(row.timeText)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .help(age ?? "Pagina nu spune la ce oră a apărut articolul")
            }
            Text(title)
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if row.badge != nil || row.wordText != nil {
                HStack(spacing: 8) {
                    if let words = row.wordText { Text(words) }
                    if let quotes = row.quoteText { Text(quotes) }
                    if let badge = row.badge {
                        pill(badge.rawValue, color: color(badge)).help(explanation(badge))
                    }
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: .capsule)
    }

    private func color(_ badge: StoryComparison.Badge) -> Color {
        switch badge {
        case .clickbait: .orange
        case .documented: .green
        case .brief: .secondary
        }
    }

    private func explanation(_ badge: StoryComparison.Badge) -> String {
        switch badge {
        case .clickbait: row.verdict.reasons.joined(separator: "\n")
        case .documented: "Text amplu, cu citate, cifre și surse oficiale"
        case .brief: "Text foarte scurt"
        }
    }
}

private struct CoverageRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.quaternary.opacity(configuration.isPressed ? 1 : 0.5), in: .rect(cornerRadius: Theme.controlRadius))
    }
}
