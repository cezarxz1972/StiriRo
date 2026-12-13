import StiriCore
import SwiftUI

/// Cards in the date edition show the exact date and time instead of a relative age.
private struct ExactCardDatesKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var exactCardDates: Bool {
        get { self[ExactCardDatesKey.self] }
        set { self[ExactCardDatesKey.self] = newValue }
    }
}

/// Byline, relative time, "ACTUALIZAT" badge, coverage badge and the "…" menu.
///
/// The time is only ever a verified publication date: an article whose date is still unknown
/// (a listing card that printed none) shows "Se verifică data…" while its page is read, then the
/// real date, and never a fabricated "chiar acum".
///
/// Layout priority: the time never truncates, the journalist's name comes next, and the
/// badges give way first (coverage shrinks to "N surse", then to its logos; "ACTUALIZAT" to an
/// icon), so a name is only shortened when the card is genuinely too narrow.
struct CardFooter: View {
    let story: RankedStory
    var showsCoverage = true

    @Environment(AppModel.self) private var model
    @Environment(\.exactCardDates) private var exactDates

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                // Byline bottom-left (journalist, else the page's desk byline), then the age.
                let verified = model.publishedDate(for: story.lead)
                let dateText = exactDates ? RomanianDate.exact(verified) : RomanianDate.smart(verified)
                let label = dateText ?? (model.isVerifyingDate(story.lead) ? RomanianDate.verifying : nil)
                if let author = model.author(for: story.lead) {
                    AuthorLink(name: author)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(minWidth: min(Double(author.count) * 6.5, 96), alignment: .leading)
                    if label != nil { Text("·") }
                }
                if let label {
                    Text(label)
                        .lineLimit(1)
                        .fixedSize()
                        .opacity(dateText == nil ? 0.7 : 1)
                        .help(verified.map { RomanianDate.full($0.date) } ?? "Data publicării se verifică pe pagina articolului")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .layoutPriority(2)
            UpdatedBadge(article: story.lead, compactable: true)
                .layoutPriority(1)
            if showsCoverage {
                CoverageBadge(story: story)
            }
            Spacer(minLength: 4)
            StoryMenu(article: story.lead)
                .layoutPriority(3)
        }
        // Priority 1 enrichment: a card without a journalist's name asks for it when shown.
        .onAppear { model.cardAppeared(story.lead) }
    }
}
