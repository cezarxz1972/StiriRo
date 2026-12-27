import StiriCore
import SwiftUI

/// Texts describing a recorded headline / summary edit.
enum RevisionText {
    /// „Publicat: 24 decembrie 2026, 13:07 · Actualizat de redacție: 24 decembrie 2026, 14:09".
    static func outletTooltip(_ article: Article) -> String? {
        article.outletEdit.map { "Publicat: \(RomanianDate.full(article.verifiedDate) ?? "dată necunoscută") · Actualizat de redacție: \(RomanianDate.full($0))" }
    }

    /// Tooltip: „Titlu anterior: „…” (actualizat la 14:05)”, „Text actualizat la 14:05” or
    /// „Rezumat actualizat la 14:05”.
    static func tooltip(_ article: Article) -> String? {
        guard let date = article.contentUpdatedAt else { return nil }
        let time = RomanianDate.hourMinute(date)
        if let previous = article.previousTitle {
            return "Titlu anterior: „\(previous)” (actualizat la \(time))" + (article.hasBodyRevision ? " · textul a fost modificat" : "")
        }
        if article.hasBodyRevision { return "Text actualizat la \(time) · clic pentru modificări" }
        return "Rezumat actualizat la \(time)"
    }
}

/// Amber that reads cleanly on light and dark card surfaces.
enum UpdateTint {
    static let foreground = Color(light: 0xA65A00, dark: 0xFFB340)
    static let background = Color(light: 0xFF9F0A, dark: 0xFF9F0A).opacity(0.16)
}

/// Small "ACTUALIZAT" capsule shown on cards and Latest rows when the outlet edited the
/// headline or summary on the same URL; the tooltip shows the previous headline and time.
struct UpdatedBadge: View {
    let article: Article
    /// An icon instead of the capsule, for a footer that is short on room.
    var compact = false
    /// Latest and search rows also mark stories the outlet itself says it edited, even when the
    /// headline stayed the same.
    var includesOutletEdits = false

    private var tooltip: String? {
        let outlet = includesOutletEdits ? RevisionText.outletTooltip(article) : nil
        let texts = [outlet, RevisionText.tooltip(article)].compactMap { $0 }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }

    var body: some View {
        if let tooltip {
            Group {
                if compact {
                    Image(systemName: "pencil.circle.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(UpdateTint.foreground)
                        .fixedSize()
                } else {
                    label
                }
            }
            .help(tooltip)
            .accessibilityLabel("Actualizat. \(tooltip)")
        }
    }

    private var label: some View {
        Text("ACTUALIZAT")
            .font(.system(size: 9.5, weight: .bold))
            .tracking(0.4)
            .foregroundStyle(UpdateTint.foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(UpdateTint.background, in: .capsule)
            .fixedSize()
    }
}

/// Compact editorial note under the Reader byline; click to open the full diff sheet
/// (headline, lead and body text, word by word).
struct ReaderRevisionNote: View {
    let article: Article
    /// What the store knows (also catches a body edit found while this reader was open).
    var revision: RevisionSnapshot?

    @Environment(AppModel.self) private var model

    private var updatedAt: Date? { [article.contentUpdatedAt, revision?.updatedAt].compactMap { $0 }.max() }
    private var previousTitle: String? { revision?.hasHeadlineChange == true ? revision?.previousTitle : article.previousTitle }
    private var bodyChanged: Bool { revision?.hasBodyChange == true || article.hasBodyRevision }

    var body: some View {
        if let date = updatedAt {
            Button {
                model.showRevision(article)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("ACTUALIZAT la \(RomanianDate.hourMinute(date))")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(UpdateTint.foreground)
                    if let previousTitle {
                        Text("· Titlu anterior: „\(previousTitle)”")
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else if bodyChanged {
                        Text("· Textul articolului a fost modificat")
                    } else {
                        Text("· Rezumat actualizat")
                    }
                    Spacer(minLength: 0)
                    Text("Vezi modificările")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(UpdateTint.foreground)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(UpdateTint.background, in: .rect(cornerRadius: Theme.controlRadius))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Arată ce a modificat redacția: titlu, rezumat și text, cuvânt cu cuvânt")
            .accessibilityLabel(RevisionText.tooltip(article) ?? "Actualizat")
            .accessibilityHint("Deschide comparația versiunilor")
        }
    }
}
