import StiriCore
import SwiftUI

/// "Comparație între redacții — Cine a dat primul": collapsed to one summary pill, expanding to
/// a timeline of every outlet that ran the story. Clicking an outlet swaps the article in the
/// reader; the panel stays open for the next one.
struct StoryComparisonSection: View {
    static let scrollID = "story-comparison"

    let article: Article
    let story: RankedStory

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct HydrationKey: Hashable {
        var isOpen: Bool
        var ids: [String]
    }

    var body: some View {
        if let comparison = model.comparison(for: story) {
            let isExpanded = model.isComparisonExpanded(for: article)
            VStack(alignment: .leading, spacing: 0) {
                header(comparison, isExpanded: isExpanded)
                if isExpanded {
                    VStack(spacing: 4) {
                        ForEach(comparison.entries) { entry in
                            ComparisonRow(entry: entry, isCurrent: entry.source == article.source) {
                                model.switchReader(to: entry.article)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                    .transition(.opacity)
                }
            }
            .background(Theme.card, in: .rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.cardBorder, lineWidth: 1) }
            .id(Self.scrollID)
            // Missing bylines and leads are read only while the panel is open and the app active;
            // closing it, leaving the article or going idle cancels the reads.
            .task(id: HydrationKey(isOpen: isExpanded && model.isBackgroundWorkAllowed, ids: comparison.entries.map(\.id))) {
                guard isExpanded, model.isBackgroundWorkAllowed else { return }
                await model.hydrateComparison(comparison.entries.map(\.article))
            }
        }
    }

    private func header(_ comparison: StoryComparison, isExpanded: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(Motion.standard(reduceMotion: reduceMotion)) {
                    model.setComparisonExpanded(!isExpanded, for: article)
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        if isExpanded {
                            Text("Comparație între redacții — Cine a dat primul")
                                .font(.headline)
                                .accessibilityAddTraits(.isHeader)
                        }
                        Text(comparison.summary)
                            .font(isExpanded ? .caption : .callout.weight(.medium))
                            .foregroundStyle(isExpanded ? .secondary : .primary)
                            .monospacedDigit()
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 10)
                .padding(.leading, 12)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "Restrânge comparația" : "Vezi cine a dat primul și cum a relatat fiecare redacție")
            .accessibilityValue(isExpanded ? "Extins" : "Restrâns")

            if isExpanded {
                Button("Copiază comparația (MD)", systemImage: "doc.on.doc") { model.copyComparison(comparison) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Copiază cronologia în format Markdown")
                    .fixedSize()
                    .padding(.trailing, 12)
            }
        }
    }
}

private struct ComparisonRow: View {
    let entry: StoryComparison.Entry
    let isCurrent: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .trailing, spacing: 4) {
                    Text(entry.timeText)
                        .font(entry.hasVerifiedTime ? .callout.weight(.semibold) : .caption)
                        .foregroundStyle(entry.hasVerifiedTime ? .primary : .secondary)
                        .multilineTextAlignment(.trailing)
                    if let delta = entry.deltaText {
                        Text(delta)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(entry.isFirstToPublish ? Color.white : Color.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(entry.isFirstToPublish ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.quaternary), in: .capsule)
                    }
                }
                .monospacedDigit()
                .frame(width: 96, alignment: .trailing)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        SourceMark(source: entry.source, size: 18)
                        Text(entry.source.displayName).font(.callout.weight(.semibold))
                        if let author = entry.author {
                            Text("· \(author)").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if isCurrent {
                            Label("Citești acum", systemImage: "book.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Theme.accent)
                                .fixedSize()
                        }
                    }
                    Text(entry.headline)
                        .font(.body.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    if !entry.lead.isEmpty {
                        Text(entry.lead)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .multilineTextAlignment(.leading)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(ComparisonRowStyle(isCurrent: isCurrent))
        .disabled(isCurrent)
        .help(isCurrent ? "Articolul deschis acum" : "Citește varianta \(entry.source.displayName)")
        .accessibilityElement(children: .combine)
    }
}

/// Keeps the open article's row at full contrast although it cannot be clicked.
private struct ComparisonRowStyle: ButtonStyle {
    let isCurrent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.quaternary.opacity(configuration.isPressed ? 1 : (isCurrent ? 0.6 : 0.25)), in: .rect(cornerRadius: 8))
    }
}
