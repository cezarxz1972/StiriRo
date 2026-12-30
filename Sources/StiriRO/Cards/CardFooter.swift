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
/// Everything sits on one line while the whole name fits. Otherwise the badges move to a line of
/// their own, so a journalist's name is only shortened when it alone is wider than the card.
struct CardFooter: View {
    let story: RankedStory
    var showsCoverage = true

    @Environment(AppModel.self) private var model
    @Environment(\.exactCardDates) private var exactDates

    private var hasBadges: Bool { (showsCoverage && story.sourceCount > 1) || story.lead.isUpdated }

    var body: some View {
        Group {
            if hasBadges {
                ViewThatFits(in: .horizontal) {
                    oneLine(compact: false)
                    oneLine(compact: true)
                    VStack(alignment: .leading, spacing: 6) {
                        byline
                        HStack(spacing: 8) {
                            badges(compact: false)
                            Spacer(minLength: 4)
                            StoryMenu(article: story.lead)
                        }
                    }
                }
            } else {
                HStack(spacing: 8) {
                    byline
                    Spacer(minLength: 4)
                    StoryMenu(article: story.lead).layoutPriority(1)
                }
            }
        }
        // Priority 1 enrichment: a card without a journalist's name asks for it when shown.
        .onAppear { model.cardAppeared(story.lead, inEdition: exactDates) }
        .onDisappear { if exactDates { model.dateEdition.cardDisappeared(story.lead) } }
    }

    private func oneLine(compact: Bool) -> some View {
        HStack(spacing: 8) {
            byline.fixedSize()
            badges(compact: compact)
            Spacer(minLength: 4)
            StoryMenu(article: story.lead)
        }
    }

    @ViewBuilder
    private func badges(compact: Bool) -> some View {
        UpdatedBadge(article: story.lead, compact: compact)
        if showsCoverage { CoverageBadge(story: story, compact: compact) }
    }

    /// Journalist (else the page's desk byline), then the age. The time never truncates.
    private var byline: some View {
        HStack(spacing: 4) {
            let verified = model.publishedDate(for: story.lead)
            let dateText = exactDates ? RomanianDate.exact(verified) : RomanianDate.smart(verified)
            let label = dateText ?? (model.isVerifyingDate(story.lead) ? RomanianDate.verifying : nil)
            if let author = model.author(for: story.lead) {
                AuthorLink(name: author)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .truncationMode(.tail)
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
    }
}
